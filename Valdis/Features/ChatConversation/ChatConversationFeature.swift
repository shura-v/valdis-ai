import ComposableArchitecture
import Foundation
import Logging

@Reducer
struct ChatConversationFeature {
    @ObservableState
    struct State: Equatable {
        enum ConnectionState: Equatable {
            case idle
            case connecting
            case connected
            case failed
        }

        enum HistoryPhase: Equatable {
            case idle
            case syncing
            case failed(String)
        }

        struct BufferedMessage: Equatable {
            var id: UUID
            var conversationId: UUID
            var payload: ConversationItemsCreateEvent.Item
            var order: Int
            var createdAt: Date
        }

        var presentedError: String?
        var activeConversationId: UUID?
        var activeProvider: ProviderSnapshot?
        var bufferedMessages: [UUID: BufferedMessage]
        var nextBufferedOrder: Int
        var isSessionConnected: Bool
        var hasRequestedPrimarySync: Bool
        var isFlushInFlight: Bool
        var isSending: Bool
        var connectionState: ConnectionState
        var historyPhase: HistoryPhase
        var sessionState: SessionState?
        var lastSentMessageId: UUID?

        init(
            presentedError: String? = nil,
            activeConversationId: UUID? = nil,
            activeProvider: ProviderSnapshot? = nil,
            bufferedMessages: [UUID: BufferedMessage] = [:],
            nextBufferedOrder: Int = 0,
            isSessionConnected: Bool = false,
            hasRequestedPrimarySync: Bool = false,
            isFlushInFlight: Bool = false,
            isSending: Bool = false,
            connectionState: ConnectionState? = nil,
            historyPhase: HistoryPhase = .idle,
            sessionState: SessionState? = nil,
            lastSentMessageId: UUID? = nil
        ) {
            self.presentedError = presentedError
            self.activeConversationId = activeConversationId
            self.activeProvider = activeProvider
            self.bufferedMessages = bufferedMessages
            self.nextBufferedOrder = nextBufferedOrder
            self.isSessionConnected = isSessionConnected
            self.hasRequestedPrimarySync = hasRequestedPrimarySync
            self.isFlushInFlight = isFlushInFlight
            self.isSending = isSending
            if let connectionState {
                self.connectionState = connectionState
                if connectionState == .connected {
                    self.isSessionConnected = true
                }
            } else {
                self.connectionState = isSessionConnected ? .connected : .idle
            }
            self.historyPhase = historyPhase
            self.sessionState = sessionState
            self.lastSentMessageId = lastSentMessageId
        }
    }

    enum DelegateAction: Equatable {
        case requestPrimarySync
        case conversationEvent(ChatListFeature.ConversationEvent)
    }

    @CasePathable
    enum Action: Equatable {
        case setActiveConversation(UUID?)
        case sendText(String)
        case retryActiveInference
        case requestHistory(shouldFlush: Bool)
        case flushBufferedMessages
        case delegate(DelegateAction)
        case sessionEvent(LlmSessionEvent)
        case _historySyncFinished(UUID, HistorySyncStatus)
        case _startSession(
            conversationId: UUID,
            provider: ProviderSnapshot,
            startup: SessionStartup?
        )
        case _localSubmissionFinished(UUID, [UUID])
        case _serverSubmissionFinished(UUID, [UUID])
        case _flushDeferred(UUID)
        case _flushResolved(UUID)
        case _pruneBuffered(UUID, [UUID])
        case _localSubmissionFailed(UUID)
        case _conversationCreationFailed(UUID, String)
        case sessionConnectivityChanged(SessionState)
    }

    struct SessionStartup: Equatable, Sendable {
        struct Recovery: Equatable, Sendable {
            var conversationId: UUID
        }

        var queueOperations: [ConversationOp]
        var recovery: Recovery?
    }

    @Dependency(\.chatSettings) var chatSettings
    @Dependency(\.chatSelection) var chatSelection
    @Dependency(\.chat) var chatClient
    @Dependency(\.date) var date
    @Dependency(\.uuid) var uuid
    @Dependency(\.capabilitySessions) var capabilitySessions
    @Dependency(\.localMessageFacet) var localMessageFacet
    @Dependency(\.serverBackedMessageFacet) var serverBackedMessageFacet
    @Dependency(\.messages) var messages
    @Dependency(\.conversations) var conversations
    @Dependency(\.history) var history

    private enum CancelID: Hashable {
        case sessionStream
        case flush(UUID)
        case historySync(UUID)
    }


    var body: some ReducerOf<Self> {
        Reduce { state, action in
            switch action {
            case let .sessionConnectivityChanged(sessionState):
                state.sessionState = sessionState
                state.isSessionConnected = sessionState.isConnected
                guard state.activeConversationId != nil else { return .none }
                let provider = state.activeProvider ?? sessionState.provider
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
                let providerWasNil = state.activeProvider == nil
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
                if id == nil {
                    state.activeProvider = nil
                }
                if id == nil || (shouldBootstrap && providerWasNil) {
                    state.hasRequestedPrimarySync = false
                }
                state.isSessionConnected = false
                state.presentedError = nil
                state.isFlushInFlight = false
                state.historyPhase = .idle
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
                    state.historyPhase = .syncing
                    effects.append(historySyncEffect(conversationId: id))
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
                    state.activeProvider = nil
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
                let shouldTrackSending = state.activeProvider?.conversationAuthority.isServerBacked ?? true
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
                let isLocalProvider = state.activeProvider?.conversationAuthority.isServerBacked == false

                let buffered = state.bufferedMessages
                    .values
                    .filter { $0.conversationId == conversationId }
                    .sorted(by: { $0.order < $1.order })
                    .map(\.payload)

                if buffered.isEmpty == false {
                    effects.append(
                        flushEffect(
                            conversationId: conversationId,
                            items: buffered,
                            isConnected: hasConnectedSession,
                            isLocalProvider: isLocalProvider
                        )
                    )
                } else if let provider = state.activeProvider {
                    if provider.conversationAuthority.isServerBacked {
                        effects.append(
                            resumeResponseAfterHistoryIfNeeded(
                                state: state,
                                conversationId: conversationId
                            )
                        )
                    } else {
                        effects.append(
                            retryLocalResponse(
                                state: state,
                                conversationId: conversationId
                            )
                        )
                    }
                }

                guard effects.isEmpty == false else { return .none }
                return .merge(effects)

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
                    let flushEffect = flushBufferedIfNeeded(state: &state, conversationId: conversationId)
                    let resumeEffect = resumeResponseAfterHistoryIfNeeded(state: state, conversationId: conversationId)
                    return .merge(flushEffect, resumeEffect)

                case let .failed(error):
                    state.historyPhase = .failed(error.message)
                    state.presentedError = error.message
                    state.isFlushInFlight = false
                    return .none

                case .skipped:
                    state.historyPhase = .idle
                    state.isSending = false
                    state.lastSentMessageId = nil
                    state.isFlushInFlight = false
                    guard let provider = state.activeProvider else {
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
                if state.activeProvider != provider {
                    state.hasRequestedPrimarySync = false
                }
                state.activeProvider = provider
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
                    state.activeProvider = nil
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
            }
        }
    }

    private func bootstrapSessionEffect(conversationId: UUID) -> Effect<Action> {
        .run { [chatSelection] send in
            guard Task.isCancelled == false else { return }
            let selectionContext = await chatSelection.llmContext()
            if let provider = selectionContext.provider {
                guard Task.isCancelled == false else { return }
                await send(
                    ._startSession(
                        conversationId: conversationId,
                        provider: provider,
                        startup: nil
                    )
                )
            } else {
                guard Task.isCancelled == false else { return }
                let payload = RealtimeErrorPayload(message: "Missing provider snapshot")
                await send(.sessionEvent(.error(payload)))
            }
        }
    }

    private func historySyncEffect(conversationId: UUID) -> Effect<Action> {
        .run { [history] send in
            let status = await history.syncConversation(conversationId)
            guard Task.isCancelled == false else { return }
            await Task.yield()
            guard Task.isCancelled == false else { return }
            await send(._historySyncFinished(conversationId, status))
        }
        .cancellable(id: CancelID.historySync(conversationId), cancelInFlight: true)
    }

    private func sessionSubscriptionEffect(
        conversationId _: UUID,
        provider: ProviderSnapshot,
        startup: SessionStartup?
    ) -> Effect<Action> {
        let startupOperations = startup?.queueOperations ?? []
        let recovery = startup?.recovery
        return .run { [capabilitySessions] send in
            do {
                try await capabilitySessions.withLlmSession { session, state in
                    if let providerID = state.provider?.id,
                       providerID != provider.id {
                        throw ProviderError.operationFailed("Mismatched provider for lease")
                    }

                    if startupOperations.isEmpty == false {
                        for operation in startupOperations {
                            await session.enqueueConversationOperation(operation)
                        }
                    }

                    if provider.conversationAuthority.requiresQueueing {
                        let flushResult = try await session.performServerBackedLifecycle(
                            attach: {},
                            hydrate: {}
                        )

                        if let flushResult, flushResult == .stalled, let recovery {
                            await send(
                                ._conversationCreationFailed(
                                    recovery.conversationId,
                                    "Conversation queue flush stalled"
                                )
                            )
                            return
                        }
                    }
                }
            } catch is CancellationError {
            } catch {
                if let recovery {
                    await send(
                        ._conversationCreationFailed(
                            recovery.conversationId,
                            "Cannot create conversation. Provider error."
                        )
                    )
                } else {
                    let payload = RealtimeErrorPayload(message: "Provider error.")
                    await send(.sessionEvent(.error(payload)))
                }
                return
            }
        }
        .cancellable(id: CancelID.sessionStream, cancelInFlight: true)
    }

    private func handleSessionEvent(
        _ event: LlmSessionEvent,
        state: inout State
    ) -> Effect<Action> {
        switch event {
        case .connected:
            state.isSessionConnected = true
            state.connectionState = .connected
            state.presentedError = nil
            var effects: [Effect<Action>] = []
            if state.hasRequestedPrimarySync == false {
                state.hasRequestedPrimarySync = true
                effects.append(.send(.delegate(.requestPrimarySync)))
            }
            if let conversationId = state.activeConversationId {
                let shouldSyncHistory = state.activeProvider?.conversationAuthority.isServerBacked ?? true
                if shouldSyncHistory {
                    if state.historyPhase != .syncing {
                        state.historyPhase = .syncing
                        effects.append(historySyncEffect(conversationId: conversationId))
                    }
                } else if state.historyPhase == .idle {
                    effects.append(flushBufferedIfNeeded(state: &state, conversationId: conversationId))
                }
            } else if state.historyPhase == .idle, state.isFlushInFlight == false {
                effects.append(.send(.flushBufferedMessages))
            }
            return .merge(effects)

        case .disconnected:
            state.isSessionConnected = false
            state.hasRequestedPrimarySync = false
            state.presentedError = nil
            state.isFlushInFlight = false
            state.connectionState = .connecting
            return .none

        case let .error(payload):
            guard state.activeConversationId != nil else { return .none }
            let normalizedErrorMessage = payload.message.trimmingCharacters(in: .whitespacesAndNewlines)
            if normalizedErrorMessage.caseInsensitiveCompare("Session cancelled") == .orderedSame {
                state.isSessionConnected = false
                state.hasRequestedPrimarySync = false
                state.presentedError = nil
                state.isFlushInFlight = false
                state.connectionState = .connecting
                return .none
            }
            state.isSessionConnected = false
            state.hasRequestedPrimarySync = false
            state.presentedError = errorMessage(payload)
            state.isFlushInFlight = false
            state.connectionState = .failed
            return .none

        case let .conversationCreated(event):
            if state.activeConversationId == event.conversationID {
                state.presentedError = nil
                state.isFlushInFlight = false
            }
            return .run { [serverBackedMessageFacet] _ in
                await serverBackedMessageFacet.handleConversationCreated(event)
            }

        case let .conversationUpdated(event):
            return .run { [serverBackedMessageFacet] _ in
                await serverBackedMessageFacet.handleConversationUpdated(event)
            }

        case let .conversationDeleted(event):
            if state.activeConversationId == event.conversationID {
                state.presentedError = nil
                state.isFlushInFlight = false
            }
            state.bufferedMessages = state.bufferedMessages.filter { _, buffered in
                buffered.conversationId != event.conversationID
            }
            return .run { [serverBackedMessageFacet] _ in
                await serverBackedMessageFacet.handleConversationDeleted(event)
            }

        case let .conversationItemAdded(item):
            conversationEventLogger.info(
                "conversation_item_added_event",
                metadata: [
                    "conversationId": .string(item.conversationID.uuidString.lowercased()),
                    "messageId": .string(item.messageID.uuidString.lowercased()),
                    "role": .string(item.role.rawValue)
                ]
            )
            state.bufferedMessages = state.bufferedMessages.filter { _, buffered in
                buffered.conversationId != item.conversationID
            }
            if state.activeConversationId == item.conversationID {
                state.presentedError = nil
            }
            if item.conversationID == state.activeConversationId,
               let lastSentMessageId = state.lastSentMessageId,
               lastSentMessageId == item.messageID {
                state.isSending = false
                state.lastSentMessageId = nil
            }
            let effects: [Effect<Action>] = [
                .run { [serverBackedMessageFacet] _ in
                    conversationEventLogger.info(
                        "promote_remote_message_start",
                        metadata: [
                            "conversationId": .string(item.conversationID.uuidString.lowercased()),
                            "messageId": .string(item.messageID.uuidString.lowercased())
                        ]
                    )
                    await serverBackedMessageFacet.handleMessageCreated(item)
                    conversationEventLogger.info(
                        "promote_remote_message_finish",
                        metadata: [
                            "conversationId": .string(item.conversationID.uuidString.lowercased()),
                            "messageId": .string(item.messageID.uuidString.lowercased())
                        ]
                    )
                }
            ]

            return .merge(effects)

        case let .conversationItemUpdated(item):
            conversationEventLogger.info(
                "conversation_item_updated_event",
                metadata: [
                    "conversationId": .string(item.conversationID.uuidString.lowercased()),
                    "messageId": .string(item.messageID.uuidString.lowercased()),
                    "role": .string(item.role.rawValue)
                ]
            )
            return .run { [serverBackedMessageFacet] _ in
                await serverBackedMessageFacet.handleMessageUpdated(item)
            }

        case let .responseCreated(response):
            if state.activeConversationId == response.conversationID {
                state.presentedError = nil
            }
            return .none

        case let .responseCompleted(response):
            if state.activeConversationId == response.conversationID {
                state.presentedError = nil
                state.isFlushInFlight = false
            }
            var effects: [Effect<Action>] = []
            if state.activeConversationId == response.conversationID,
               state.historyPhase == .idle,
               state.bufferedMessages
               .values
               .contains(where: { $0.conversationId == response.conversationID }) {
                effects.append(.send(.flushBufferedMessages))
            }
            return effects.isEmpty ? .none : .merge(effects)

        case let .responseFailed(response):
            if state.activeConversationId == response.conversationID {
                state.presentedError = errorMessage(response.error)
                state.isFlushInFlight = false
            }
            var effects: [Effect<Action>] = []
            if state.activeConversationId == response.conversationID,
               state.historyPhase == .idle,
               state.bufferedMessages
               .values
               .contains(where: { $0.conversationId == response.conversationID }) {
                effects.append(.send(.flushBufferedMessages))
            }
            return effects.isEmpty ? .none : .merge(effects)

        case let .responseCancelled(response):
            if state.activeConversationId == response.conversationID {
                state.presentedError = nil
                state.isFlushInFlight = false
            }
            var effects: [Effect<Action>] = []
            if state.activeConversationId == response.conversationID,
               state.historyPhase == .idle,
               state.bufferedMessages
               .values
               .contains(where: { $0.conversationId == response.conversationID }) {
                effects.append(.send(.flushBufferedMessages))
            }
            return effects.isEmpty ? .none : .merge(effects)

        case .providerTagsResponse, .unknown:
            return .none
        }
    }

    private func flushEffect(
        conversationId: UUID,
        items: [ConversationItemsCreateEvent.Item],
        isConnected: Bool,
        isLocalProvider: Bool
    ) -> Effect<Action> {
        guard items.isEmpty == false else { return .none }
        return .run { [
            chatClient,
            chatSelection,
            localMessageFacet,
            serverBackedMessageFacet,
            messages,
            uuid
        ] send in
            var pendingItems = items
            let requestedCount = items.count
            if let stored = try? await messages.orderedMessages(conversationId) {
                let persistedIds = Set(stored.map(\.id))
                let completed = pendingItems.filter { persistedIds.contains($0.id) }
                if completed.isEmpty == false {
                    await send(._pruneBuffered(conversationId, completed.map(\.id)))
                }
                pendingItems = pendingItems.filter { persistedIds.contains($0.id) == false }
            }

            sendLogger.debug(
                "flush_pending_ready",
                metadata: sendMetadata(
                    conversationId: conversationId,
                    extra: [
                        "requested_count": .string("\(requestedCount)"),
                        "ready_count": .string("\(pendingItems.count)")
                    ]
                )
            )

            guard pendingItems.isEmpty == false else {
                sendLogger.debug(
                    "flush_resolved_no_pending",
                    metadata: sendMetadata(conversationId: conversationId)
                )
                await send(._flushResolved(conversationId))
                return
            }

            let selectionContext = await chatSelection.llmContext()
            guard let provider = selectionContext.provider else {
                sendLogger.error(
                    "flush_failed_missing_provider",
                    metadata: sendMetadata(conversationId: conversationId)
                )
                return
            }
            let selection = selectionContext.selection
            let requestID = pendingItems.first?.id ?? uuid.next()
            let responseID = uuid.next()
            let batchMessageIDs = pendingItems
                .map { $0.id.uuidString.lowercased() }
                .joined(separator: ",")
            sendLogger.info(
                "flush_batch_ready",
                metadata: sendMetadata(
                    conversationId: conversationId,
                    extra: [
                        "message_ids": .string(batchMessageIDs),
                        "item_count": .string("\(pendingItems.count)")
                    ]
                )
            )

            if provider.conversationAuthority.isServerBacked == false {
                let ingestRequest = LocalMessageRequest(
                    session: nil,
                    conversationID: conversationId,
                    items: pendingItems,
                    params: selection?.params,
                    source: .ui
                )

                do {
                    sendLogger.info(
                        "local_submit_started",
                        metadata: sendMetadata(
                            conversationId: conversationId,
                            extra: ["item_count": .string("\(pendingItems.count)")]
                        )
                    )
                    try await localMessageFacet.ingest(ingestRequest)
                    let responseRequest = LocalMessageRequest(
                        session: nil,
                        conversationID: conversationId,
                        items: [],
                        model: selection?.resourceID,
                        params: selection?.params,
                        source: .ui,
                        replyTo: pendingItems.last?.id,
                        requestID: requestID,
                        responseID: responseID
                    )
                    let messageIds = pendingItems.map(\.id)
                    await send(
                        ._localSubmissionFinished(
                            conversationId,
                            messageIds
                        )
                    )
                    try await localMessageFacet.startResponse(responseRequest)
                    sendLogger.info(
                        "local_submit_finished",
                        metadata: sendMetadata(
                            conversationId: conversationId,
                            extra: ["item_count": .string("\(pendingItems.count)")]
                        )
                    )
                } catch {
                    sendLogger.error(
                        "local_submit_failed",
                        metadata: sendMetadata(
                            conversationId: conversationId,
                            extra: ["error": .string(error.localizedDescription)]
                        )
                    )
                    let payload = RealtimeErrorPayload(message: error.localizedDescription)
                    await send(.sessionEvent(.error(payload)))
                    await send(._localSubmissionFailed(conversationId))
                }
                return
            }

            let requiresConnection = await chatClient.requiresConnection(conversationId)
            if requiresConnection && isConnected == false {
                sendLogger.debug(
                    "flush_deferred_waiting_connection",
                    metadata: sendMetadata(
                        conversationId: conversationId,
                        extra: ["requires_connection": .bool(true)]
                    )
                )
                await send(._flushDeferred(conversationId))
                return
            }
            let submitRequest = ServerBackedMessageSubmitRequest(
                provider: provider,
                conversationID: conversationId,
                requestID: requestID,
                responseID: responseID,
                items: pendingItems,
                model: selection?.resourceID ?? "",
                params: selection?.params
            )
            do {
                sendLogger.info(
                    "server_submit_started",
                    metadata: sendMetadata(
                        conversationId: conversationId,
                        extra: [
                            "item_count": .string("\(pendingItems.count)"),
                            "provider_id": .string(provider.id.uuidString.lowercased())
                        ]
                    )
                )
                let result = try await serverBackedMessageFacet.submit(submitRequest)
                sendLogger.info(
                    "server_submit_finished",
                    metadata: sendMetadata(
                        conversationId: conversationId,
                        extra: [
                            "message_count": .string("\(result.messageIDs.count)"),
                            "provider_id": .string(provider.id.uuidString.lowercased())
                        ]
                    )
                )
                await send(
                    ._serverSubmissionFinished(
                        conversationId,
                        result.messageIDs
                    )
                )
            } catch let error as ChatClientError {
                switch error {
                case .sessionUnavailable, .sessionNotConnected:
                    sendLogger.debug(
                        "server_submit_deferred_session_unavailable",
                        metadata: sendMetadata(
                            conversationId: conversationId,
                            extra: ["provider_id": .string(provider.id.uuidString.lowercased())]
                        )
                    )
                    await send(._flushDeferred(conversationId))
                default:
                    sendLogger.error(
                        "server_submit_failed",
                        metadata: sendMetadata(
                            conversationId: conversationId,
                            extra: [
                                "provider_id": .string(provider.id.uuidString.lowercased()),
                                "error": .string(String(describing: error))
                            ]
                        )
                    )
                    let payload = RealtimeErrorPayload(message: String(describing: error))
                    await send(.sessionEvent(.error(payload)))
                }
            } catch {
                sendLogger.error(
                    "server_submit_failed",
                    metadata: sendMetadata(
                        conversationId: conversationId,
                        extra: [
                            "provider_id": .string(provider.id.uuidString.lowercased()),
                            "error": .string(String(describing: error))
                        ]
                    )
                )
                let payload = RealtimeErrorPayload(message: String(describing: error))
                await send(.sessionEvent(.error(payload)))
            }
        }
        .cancellable(
            id: CancelID.flush(conversationId),
            cancelInFlight: isLocalProvider == false
        )
    }

    private func flushBufferedIfNeeded(state: inout State, conversationId: UUID) -> Effect<Action> {
        guard state.isFlushInFlight == false else { return .none }
        let buffered = state.bufferedMessages
            .values
            .filter { $0.conversationId == conversationId }
            .sorted(by: { $0.order < $1.order })
            .map(\.payload)
        guard buffered.isEmpty == false else { return .none }
        state.isFlushInFlight = true
        let hasConnectedSession = state.hasConnectedSession
        let isLocalProvider = state.activeProvider?.conversationAuthority.isServerBacked == false
        sendLogger.debug(
            "flush_buffered_start",
            metadata: sendMetadata(
                conversationId: conversationId,
                extra: [
                    "buffered_count": .string("\(buffered.count)"),
                    "is_connected": .bool(hasConnectedSession)
                ]
            )
        )
        return flushEffect(
            conversationId: conversationId,
            items: buffered,
            isConnected: hasConnectedSession,
            isLocalProvider: isLocalProvider
        )
    }
}

private extension ChatConversationFeature {
    func retryLocalResponse(
        state: State,
        conversationId: UUID
    ) -> Effect<Action> {
        guard state.historyPhase == .idle else { return .none }
        guard state.isFlushInFlight == false else { return .none }
        guard state.bufferedMessages.values.contains(where: { $0.conversationId == conversationId }) == false else {
            return .none
        }
        guard let providerSnapshot = state.activeProvider,
              providerSnapshot.conversationAuthority.isServerBacked == false else {
            return .none
        }

        return .run { [
            messages,
            chatSelection,
            localMessageFacet,
            uuid,
            providerSnapshot,
            conversationId
        ] send in
            do {
                let ordered = try await messages.orderedMessages(conversationId)
                guard let replyTo = ordered.last(where: { $0.role == .user })?.id else {
                    retryLogger.debug(
                        "local_retry_skipped_no_user_tail",
                        metadata: ["conversation_id": .string(conversationId.uuidString.lowercased())]
                    )
                    return
                }

                let selectionContext = await chatSelection.llmContext()
                guard let provider = selectionContext.provider else {
                    retryLogger.debug(
                        "local_retry_skipped_missing_provider",
                        metadata: ["conversation_id": .string(conversationId.uuidString.lowercased())]
                    )
                    return
                }

                guard provider.id == providerSnapshot.id else {
                    retryLogger.debug(
                        "local_retry_skipped_descriptor_mismatch",
                        metadata: [
                            "conversation_id": .string(conversationId.uuidString.lowercased()),
                            "expected_provider": .string(providerSnapshot.id.uuidString.lowercased()),
                            "actual_provider": .string(provider.id.uuidString.lowercased())
                        ]
                    )
                    return
                }

                let selection = selectionContext.selection
                let requestID = uuid.next()
                let responseID = uuid.next()

                let request = LocalMessageRequest(
                    conversationID: conversationId,
                    items: [],
                    model: selection?.resourceID,
                    params: selection?.params,
                    source: .ui,
                    replyTo: replyTo,
                    requestID: requestID,
                    responseID: responseID
                )

                try await localMessageFacet.startResponse(request)
            } catch {
                retryLogger.error(
                    "local_retry_failed",
                    metadata: [
                        "conversation_id": .string(conversationId.uuidString.lowercased()),
                        "error": .string(String(describing: error))
                    ]
                )
                let payload = RealtimeErrorPayload(message: String(describing: error))
                await send(.sessionEvent(.error(payload)))
            }
        }
    }

    func resumeResponseAfterHistoryIfNeeded(
        state: State,
        conversationId: UUID
    ) -> Effect<Action> {
        guard state.historyPhase == .idle else { return .none }
        guard state.isFlushInFlight == false else { return .none }
        guard state.bufferedMessages.values.contains(where: { $0.conversationId == conversationId }) == false else {
            return .none
        }
        guard let providerSnapshot = state.activeProvider,
              providerSnapshot.conversationAuthority.isServerBacked else {
            return .none
        }

        let isSessionConnected = state.hasConnectedSession
        return .run { [
            messages,
            conversations,
            chatSelection,
            serverBackedMessageFacet,
            uuid,
            providerSnapshot,
            chatClient,
            isSessionConnected,
            conversationId
        ] send in
            if await chatClient.requiresConnection(conversationId), isSessionConnected == false {
                return
            }

            guard Task.isCancelled == false else { return }

            do {
                if let snapshot = try await conversations.snapshot(conversationId) {
                    switch snapshot.state {
                    case .streaming:
                        return
                    case .idle, .error:
                        break
                    }
                }

                let ordered = try await messages.orderedMessages(conversationId)
                guard ordered.last?.role == .user else { return }

                let selectionContext = await chatSelection.llmContext()
                guard let provider = selectionContext.provider else {
                    resumeLogger.debug(
                        "history_resume_skipped_missing_provider",
                        metadata: ["conversation_id": .string(conversationId.uuidString.lowercased())]
                    )
                    return
                }

                guard provider.id == providerSnapshot.id else {
                    resumeLogger.debug(
                        "history_resume_skipped_descriptor_mismatch",
                        metadata: [
                            "conversation_id": .string(conversationId.uuidString.lowercased()),
                            "expected_provider": .string(providerSnapshot.id.uuidString.lowercased()),
                            "actual_provider": .string(provider.id.uuidString.lowercased())
                        ]
                    )
                    return
                }

                let selection = selectionContext.selection
                let requestID = uuid.next()
                let responseID = uuid.next()

                let resumeRequest = ServerBackedResponseResumeRequest(
                    provider: provider,
                    conversationID: conversationId,
                    requestID: requestID,
                    responseID: responseID,
                    model: selection?.resourceID ?? "",
                    params: selection?.params,
                    replyTo: nil
                )

                try await serverBackedMessageFacet.resumeResponse(resumeRequest)
            } catch let error as ChatClientError {
                switch error {
                case .sessionUnavailable, .sessionNotConnected:
                    resumeLogger.debug(
                        "history_resume_skipped_session_unavailable",
                        metadata: ["conversation_id": .string(conversationId.uuidString.lowercased())]
                    )
                    return
                default:
                    resumeLogger.error(
                        "history_resume_submit_failed",
                        metadata: [
                            "conversation_id": .string(conversationId.uuidString.lowercased()),
                            "error": .string(String(describing: error))
                        ]
                    )
                    let payload = RealtimeErrorPayload(message: String(describing: error))
                    await send(.sessionEvent(.error(payload)))
                }
            } catch {
                resumeLogger.error(
                    "history_resume_submit_failed",
                    metadata: [
                        "conversation_id": .string(conversationId.uuidString.lowercased()),
                        "error": .string(String(describing: error))
                    ]
                )
                let payload = RealtimeErrorPayload(message: String(describing: error))
                await send(.sessionEvent(.error(payload)))
            }
        }
    }
}

private extension ChatConversationFeature.State {
    var hasConnectedSession: Bool {
        if let sessionState {
            return sessionState.isConnected
        }
        return isSessionConnected
    }
}

private let resumeLogger = Logger(label: "ChatConversationFeature.Resume")
private let retryLogger = Logger(label: "ChatConversationFeature.Retry")
private let sendLogger = Logger(label: "ChatConversationFeature.Send")
private let conversationEventLogger = Logger(label: "ChatConversationFeature.Events")
private let serverBackedConnectionErrorMessage =
    "Can't connect to the server. Make sure your Mac or VPN is online."

private func sendMetadata(
    conversationId: UUID,
    extra: Logger.Metadata = [:]
) -> Logger.Metadata {
    var metadata = extra
    metadata["conversation_id"] = .string(conversationId.uuidString.lowercased())
    return metadata
}

private func errorMessage(_ payload: RealtimeErrorPayload) -> String {
    let headline = payload.displayMessage
    if headline.hasSuffix(".") {
        return headline
    }
    return "\(headline)."
}

private func sessionFailureDisplayMessage(
    provider: ProviderSnapshot?,
    failure: SessionFailure?
) -> String {
    if provider?.conversationAuthority.isServerBacked == true {
        return serverBackedConnectionErrorMessage
    }
    if let failure {
        return failure.displayMessage
    }
    return "Session failed"
}

private extension Logger.MetadataValue {
    static func bool(_ value: Bool) -> Logger.MetadataValue {
        .string(value ? "true" : "false")
    }
}

private extension ChatConversationFeature.State.HistoryPhase {
    var logValue: String {
        switch self {
        case .idle:
            return "idle"
        case .syncing:
            return "syncing"
        case let .failed(message):
            return "failed:\(message)"
        }
    }

    var metadataValue: Logger.MetadataValue {
        .string(logValue)
    }
}
