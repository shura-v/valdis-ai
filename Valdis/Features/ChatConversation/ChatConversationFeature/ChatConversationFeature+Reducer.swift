import ComposableArchitecture
import Foundation
import Logging

extension ChatConversationFeature {
    func reduce(into state: inout State, action: Action) -> Effect<Action> {
        switch action {
        case let .sessionConnectivityChanged(sessionState):
            state.sessionState = sessionState
            state.isSessionConnected = sessionState.isConnected
            guard state.activeConversationId != nil else { return .none }
            let provider = sessionState.provider
            switch sessionState.phase {
            case .connected, .noop:
                guard state.connectionState != .connected else { return .none }
                return .send(.sessionEvent(.connected))

            case .failed:
                guard state.connectionState != .failed else { return .none }
                let message = sessionFailureDisplayMessage(
                    provider: provider,
                    failure: sessionState.failure
                )
                let payload = RealtimeErrorPayload(message: message)
                return .send(.sessionEvent(.error(payload)))

            case .connecting, .idle, .disconnecting:
                guard state.connectionState == .connected else { return .none }
                let disconnection = RealtimeSessionDisconnection(
                    reason: sessionState.failure.map {
                        sessionFailureDisplayMessage(provider: provider, failure: $0)
                    },
                    willRetry: sessionState.phase == .connecting
                )
                return .send(.sessionEvent(.disconnected(disconnection)))
            }

        case let .setActiveConversation(id):
            let previousConversationId = state.activeConversationId
            let isSameConversation = previousConversationId == id
            let providerWasNil = state.sessionState?.provider == nil
            let wasConnected = state.hasConnectedSession
            let shouldBootstrap = id != nil && (
                isSameConversation == false ||
                    providerWasNil ||
                    wasConnected == false
            )

            if isSameConversation, shouldBootstrap == false {
                return .none
            }

            if previousConversationId != id {
                state.isSending = false
                state.lastSentMessageId = nil
            }

            state.activeConversationId = id
            if id == nil || (shouldBootstrap && providerWasNil) {
                state.hasRequestedPrimarySync = false
            }
            state.isSessionConnected = false
            state.presentedError = nil
            state.isFlushInFlight = false
            state.historyPhase = .idle
            state.isHistoryTransportBlocked = false
            state.isHistoryManualRetryInFlight = false
            if id == nil {
                state.connectionState = .idle
            } else if shouldBootstrap {
                state.connectionState = .connecting
            }

            var effects: [Effect<Action>] = [
                .run { [chatSettings] _ in
                    await chatSettings.setActiveConversationId(id)
                }
            ]

            if let previousConversationId {
                effects.append(.cancel(id: CancelID.flush(previousConversationId)))
                effects.append(.cancel(id: CancelID.historySync(previousConversationId)))
            }

            effects.append(.cancel(id: CancelID.sessionStream))

            if let id, shouldBootstrap {
                if state.shouldSyncHistory {
                    state.historyPhase = .syncing
                    effects.append(historySyncEffect(conversationId: id))
                }
                effects.append(bootstrapSessionEffect(conversationId: id))
            }
            if let sessionState = state.sessionState {
                effects.append(.send(.sessionConnectivityChanged(sessionState)))
            }

            return .merge(effects)

        case let .sendText(text):
            let normalized = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard normalized.isEmpty == false else { return .none }

            var conversationId = state.activeConversationId
            var createdConversationId: UUID?

            if conversationId == nil {
                let newId = uuid.next()
                conversationId = newId
                createdConversationId = newId
                state.activeConversationId = newId
                state.presentedError = nil
                state.isSessionConnected = false
                state.hasRequestedPrimarySync = false
                state.isFlushInFlight = false
                state.connectionState = .connecting
            }

            guard let conversationId else { return .none }

            state.nextBufferedOrder += 1
            let messageId = uuid.next()
            let now = date()
            state.bufferedMessages[messageId] = .init(
                id: messageId,
                conversationId: conversationId,
                payload: .init(text: normalized, id: messageId),
                order: state.nextBufferedOrder,
                createdAt: now
            )
            let shouldTrackSending = state.shouldSyncHistory
            if shouldTrackSending {
                state.isSending = true
                state.lastSentMessageId = messageId
            } else {
                state.isSending = false
                state.lastSentMessageId = nil
            }

            let resolvedConversationID = conversationId
            let createdConversationID = createdConversationId
            let timestamp = now
            let shouldFlushImmediately = state.historyPhase == .idle
            let historyPhaseDescription = state.historyPhase.logValue

            var effects: [Effect<Action>] = []

            let bufferedCountForConversation = state.bufferedMessages
                .values
                .filter { $0.conversationId == conversationId }
                .count
            sendLogger.debug(
                "buffer_enqueued",
                metadata: sendMetadata(
                    conversationId: conversationId,
                    extra: [
                        "message_id": .string(messageId.uuidString.lowercased()),
                        "history_phase": .string(historyPhaseDescription),
                        "should_flush_immediately": .bool(shouldFlushImmediately),
                        "buffered_count": .string("\(bufferedCountForConversation)")
                    ]
                )
            )

            effects.append(
                .run { [
                    chatSettings,
                    chatSelection,
                    timestamp,
                    serverBackedMessageFacet,
                    resolvedConversationID,
                    messageId,
                    normalized,
                    shouldFlushImmediately,
                    historyPhaseDescription
                ] send in
                    sendLogger.info(
                        "stage_temp_message_enqueued",
                        metadata: sendMetadata(
                            conversationId: resolvedConversationID,
                            extra: [
                                "message_id": .string(messageId.uuidString.lowercased()),
                                "text_length": .string("\(normalized.count)"),
                                "history_phase": .string(historyPhaseDescription)
                            ]
                        )
                    )
                    if let createdConversationID {
                        await chatSettings.setActiveConversationId(createdConversationID)
                    }

                    let selectionContext = await chatSelection.llmContext()
                    guard let provider = selectionContext.provider else {
                        let payload = RealtimeErrorPayload(
                            message: "Missing provider snapshot"
                        )
                        await send(.sessionEvent(.error(payload)))
                        return
                    }

                    let authority = provider.conversationAuthority

                    if authority.isServerBacked {
                        let stageRequest = ServerBackedMessageStageRequest(
                            provider: provider,
                            conversationID: resolvedConversationID,
                            messageID: messageId,
                            text: normalized,
                            createdAt: timestamp,
                            isNewConversation: createdConversationID != nil
                        )

                        do {
                            try await serverBackedMessageFacet.stage(stageRequest)
                            sendLogger.info(
                                "stage_effect_finished",
                                metadata: sendMetadata(
                                    conversationId: resolvedConversationID,
                                    extra: [
                                        "message_id": .string(messageId.uuidString.lowercased()),
                                        "history_phase": .string(historyPhaseDescription),
                                        "should_flush_immediately": .bool(shouldFlushImmediately)
                                    ]
                                )
                            )
                        } catch {
                            sendLogger.error(
                                "stage_effect_failed",
                                metadata: sendMetadata(
                                    conversationId: resolvedConversationID,
                                    extra: [
                                        "message_id": .string(messageId.uuidString.lowercased()),
                                        "history_phase": .string(historyPhaseDescription),
                                        "error": .string(String(describing: error))
                                    ]
                                )
                            )
                            if let createdConversationID {
                                await send(
                                    ._conversationCreationFailed(
                                        createdConversationID,
                                        String(describing: error)
                                    )
                                )
                            }
                            return
                        }
                    }

                    if let createdConversationID {
                        let startup = SessionStartup(
                            queueOperations: [],
                            recovery: .init(conversationId: createdConversationID)
                        )
                        await send(
                            ._startSession(
                                conversationId: createdConversationID,
                                provider: provider,
                                startup: startup
                            )
                        )
                    }

                    if shouldFlushImmediately {
                        sendLogger.debug(
                            "stage_requesting_flush",
                            metadata: sendMetadata(
                                conversationId: resolvedConversationID,
                                extra: [
                                    "message_id": .string(messageId.uuidString.lowercased()),
                                    "history_phase": .string(historyPhaseDescription)
                                ]
                            )
                        )
                        await send(.flushBufferedMessages)
                    } else {
                        sendLogger.debug(
                            "stage_waiting_for_history_phase",
                            metadata: sendMetadata(
                                conversationId: resolvedConversationID,
                                extra: [
                                    "message_id": .string(messageId.uuidString.lowercased()),
                                    "history_phase": .string(historyPhaseDescription)
                                ]
                            )
                        )
                    }
                }
            )

            return .merge(effects)

        case .retryActiveInference:
            guard let conversationId = state.activeConversationId else { return .none }

            var effects: [Effect<Action>] = []

            if state.presentedError != nil {
                state.presentedError = nil
            }
            let hasConnectedSession = state.hasConnectedSession
            let isLocalProvider = state.isLocalProvider
            let promptMode = state.promptMode

            let bufferedMessages = state.bufferedMessages
                .values
                .filter { $0.conversationId == conversationId }
                .sorted(by: { $0.order < $1.order })
            let buffered = bufferedMessages.map(\.payload)

            if buffered.isEmpty == false {
                effects.append(
                    flushEffect(
                        conversationId: conversationId,
                        items: buffered,
                        isConnected: hasConnectedSession,
                        isLocalProvider: isLocalProvider,
                        promptMode: state.promptMode
                    )
                )
            } else if let provider = state.provider {
                if provider.conversationAuthority.isServerBacked {
                    effects.append(
                        resumeResponseAfterHistoryIfNeeded(
                            state: state,
                            conversationId: conversationId,
                            promptMode: promptMode
                        )
                    )
                } else {
                    effects.append(
                        retryLocalResponse(
                            state: state,
                            conversationId: conversationId,
                            promptMode: promptMode
                        )
                    )
                }
            }

            guard effects.isEmpty == false else { return .none }
            return .merge(effects)

        case .retryHistorySync:
            guard let conversationId = state.activeConversationId else { return .none }
            guard state.isHistoryTransportBlocked else { return .none }
            guard state.historyPhase.allowsManualRetry else { return .none }
            state.isHistoryManualRetryInFlight = true
            state.presentedError = nil
            state.historyPhase = .syncing
            return historySyncEffect(conversationId: conversationId, mode: .manualRetry)

        case .requestHistory(shouldFlush: _):
            return .none

        case .flushBufferedMessages:
            guard let activeConversationId = state.activeConversationId else {
                sendLogger.debug("flush_skipped_no_active_conversation")
                return .none
            }
            guard state.historyPhase == .idle else {
                sendLogger.debug(
                    "flush_skipped_history_phase",
                    metadata: sendMetadata(
                        conversationId: activeConversationId,
                        extra: ["history_phase": state.historyPhase.metadataValue]
                    )
                )
                return .none
            }
            sendLogger.debug(
                "flush_accepted",
                metadata: sendMetadata(
                    conversationId: activeConversationId,
                    extra: [
                        "buffered_count": .string(
                            "\(state.bufferedMessages.values.filter { $0.conversationId == activeConversationId }.count)"
                        )
                    ]
                )
            )
            return flushBufferedIfNeeded(state: &state, conversationId: activeConversationId)

        case .delegate:
            return .none

        case let ._historySyncFinished(conversationId, status):
            guard state.activeConversationId == conversationId else { return .none }
            switch status {
            case .success:
                state.historyPhase = .idle
                state.isSending = false
                state.lastSentMessageId = nil
                state.isHistoryTransportBlocked = false
                state.isHistoryManualRetryInFlight = false
                state.presentedError = nil
                let flushEffect = flushBufferedIfNeeded(state: &state, conversationId: conversationId)
                let resumeEffect = resumeResponseAfterHistoryIfNeeded(
                    state: state,
                    conversationId: conversationId,
                    promptMode: state.promptMode
                )
                return .merge(flushEffect, resumeEffect)

            case let .failed(error):
                let wasManualRetry = state.isHistoryManualRetryInFlight
                let isTransportFailure = error.details["reason"] == "connection_unavailable"
                state.historyPhase = .failed(error.message)
                state.isHistoryManualRetryInFlight = false
                state.isHistoryTransportBlocked = isTransportFailure
                if isTransportFailure, wasManualRetry {
                    state.presentedError = historyTransportRetryGuidance
                } else {
                    state.presentedError = error.message
                }
                state.isFlushInFlight = false
                return .none

            case .skipped:
                state.historyPhase = .idle
                state.isSending = false
                state.lastSentMessageId = nil
                state.isHistoryManualRetryInFlight = false
                state.isFlushInFlight = false
            guard let provider = state.provider else {
                    return flushBufferedIfNeeded(state: &state, conversationId: conversationId)
                }
                if provider.conversationAuthority.isServerBacked {
                    resumeLogger.debug(
                        "history_sync_skipped_server_provider",
                        metadata: ["provider_id": .string(provider.id.uuidString.lowercased())]
                    )
                }
                return flushBufferedIfNeeded(state: &state, conversationId: conversationId)
        }

    case let .sessionEvent(event):
        return handleSessionEvent(event, state: &state)

        case let ._startSession(conversationId, provider, startup):
            guard state.activeConversationId == conversationId else { return .none }
            if state.sessionState?.provider?.id != provider.id {
                state.hasRequestedPrimarySync = false
            }
            state.connectionState = .connecting
            var effects: [Effect<Action>] = []
            if provider.conversationAuthority.isServerBacked == false {
                state.historyPhase = .idle
                state.isSending = false
                state.lastSentMessageId = nil
                effects.append(.cancel(id: CancelID.historySync(conversationId)))
                effects.append(flushBufferedIfNeeded(state: &state, conversationId: conversationId))
            }
            effects.append(
                sessionSubscriptionEffect(
                conversationId: conversationId,
                provider: provider,
                startup: startup
            )
            )
            return .merge(effects)

    case let ._localSubmissionFinished(conversationId, messageIds):
        state.isFlushInFlight = false
        for messageId in messageIds {
            state.bufferedMessages.removeValue(forKey: messageId)
        }
        guard state.activeConversationId == conversationId else { return .none }
        state.presentedError = nil
        if let lastSentMessageId = state.lastSentMessageId,
           messageIds.contains(lastSentMessageId) {
            state.isSending = false
            state.lastSentMessageId = nil
        }
        if state.bufferedMessages
            .values
            .contains(where: { $0.conversationId == conversationId }),
           state.historyPhase == .idle {
            return .send(.flushBufferedMessages)
        }
        return .none

    case let ._serverSubmissionFinished(conversationId, messageIds):
        state.isFlushInFlight = false
        for messageId in messageIds {
            state.bufferedMessages.removeValue(forKey: messageId)
        }
        guard state.activeConversationId == conversationId else { return .none }
        state.presentedError = nil
        if let lastSentMessageId = state.lastSentMessageId,
           messageIds.contains(lastSentMessageId) {
            state.isSending = false
            state.lastSentMessageId = nil
        }
        if state.bufferedMessages
            .values
            .contains(where: { $0.conversationId == conversationId }),
           state.historyPhase == .idle {
            return .send(.flushBufferedMessages)
        }
            return .none

        case let ._flushDeferred(conversationId):
            if state.activeConversationId == conversationId {
                state.presentedError = nil
                state.isFlushInFlight = false
            }
            return .none

        case let ._flushResolved(conversationId):
            if state.activeConversationId == conversationId {
                state.presentedError = nil
                state.isFlushInFlight = false
            }
            return .none

        case let ._pruneBuffered(conversationId, messageIds):
            let removable = Set(messageIds)
            state.bufferedMessages = state.bufferedMessages.filter { id, buffered in
                guard buffered.conversationId == conversationId else { return true }
                return removable.contains(id) == false
            }
            return .none

        case ._localSubmissionFailed(_):
            state.isFlushInFlight = false
            return .none

        case let ._conversationCreationFailed(conversationId, message):
            state.bufferedMessages = state.bufferedMessages.filter {
                $0.value.conversationId != conversationId
            }
            if state.activeConversationId == conversationId {
                state.isSending = false
                state.lastSentMessageId = nil
                state.activeConversationId = nil
                state.presentedError = message
                state.isSessionConnected = false
                state.hasRequestedPrimarySync = false
                state.connectionState = .failed
                return .merge([
                    .cancel(id: CancelID.sessionStream),
                    .run { [chatSettings] _ in
                        await chatSettings.setActiveConversationId(nil)
                    }
                ])
            }
            return .none

        case let .setPromptMode(mode):
            state.promptMode = mode
            return .none
        }
    }
}
