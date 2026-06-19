import ComposableArchitecture
import Foundation
import Logging

extension ChatConversationFeature {
    func handleSessionEvent(
        _ event: LlmSessionEvent,
        state: inout State
    ) -> Effect<Action> {
        switch event {
        case .connected:
            state.isSessionConnected = true
            state.connectionState = .connected
            state.presentedError = nil
            state.presentedAppError = nil
            var effects: [Effect<Action>] = []
            if state.hasRequestedPrimarySync == false {
                state.hasRequestedPrimarySync = true
                effects.append(.send(.delegate(.requestPrimarySync)))
            }
            if let conversationId = state.activeConversationId {
                if state.shouldSyncHistory {
                    if state.historyPhase != .syncing {
                        state.historyPhase = .syncing
                        effects.append(historySyncEffect(conversationId: conversationId))
                    }
                }
            }
            return .merge(effects)

        case .disconnected:
            state.isSessionConnected = false
            state.hasRequestedPrimarySync = false
            state.presentedError = nil
            state.presentedAppError = nil
            state.isFlushInFlight = false
            state.connectionState = .connecting
            return .none

        case let .error(payload):
            guard state.activeConversationId != nil else { return .none }
            let normalizedErrorMessage = payload.message.trimmingCharacters(in: .whitespacesAndNewlines)
            if normalizedErrorMessage.caseInsensitiveCompare("Session cancelled") == .orderedSame {
                state.isSessionConnected = false
                state.hasRequestedPrimarySync = false
                state.shouldCreateServerResponseAfterHistorySync = false
                state.presentedError = nil
                state.presentedAppError = nil
                state.isFlushInFlight = false
                state.connectionState = .connecting
                return .none
            }
            state.isSessionConnected = false
            state.hasRequestedPrimarySync = false
            state.shouldCreateServerResponseAfterHistorySync = false
            let appError = AppError.from(realtimePayload: payload)
            state.presentedAppError = appError
            state.presentedError = payloadCarriesTypedAppError(payload)
                ? appError.userFacingMessage
                : errorMessage(payload)
            state.isFlushInFlight = false
            state.connectionState = .failed
            return .none

        case let .conversationCreated(event):
            if state.activeConversationId == event.conversationID {
                state.presentedError = nil
                state.presentedAppError = nil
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
            let isActiveConversation = state.activeConversationId == event.conversationID
            if isActiveConversation {
                state.presentedError = nil
                state.presentedAppError = nil
                state.isFlushInFlight = false
            }
            let handleDeletion = Effect<Action>.run { [serverBackedMessageFacet] _ in
                await serverBackedMessageFacet.handleConversationDeleted(event)
            }
            if isActiveConversation {
                return .merge(
                    .send(.setActiveConversation(nil)),
                    handleDeletion
                )
            }
            return handleDeletion

        case let .conversationItemAdded(item):
            conversationEventLogger.info(
                "conversation_item_added_event",
                metadata: [
                    "conversationId": .string(item.conversationID.uuidString.lowercased()),
                    "messageId": .string(item.messageID.uuidString.lowercased()),
                    "role": .string(item.role.rawValue)
                ]
            )
            if state.activeConversationId == item.conversationID {
                state.presentedError = nil
                state.presentedAppError = nil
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
            let shouldAdvanceCursor = item.role == .user
            if shouldAdvanceCursor {
                let conversationID = item.conversationID
                let candidate = HistorySyncCursor(
                    lastUpdatedAt: item.updatedAt,
                    lastMessageID: item.messageID
                )
                var ackEffects = effects
                ackEffects.append(
                    .run { [historySyncStateClient] _ in
                        let current = await historySyncStateClient.loadCursor(for: conversationID)
                        guard candidate.isLexicographicallyAfter(current) else { return }
                        do {
                            try await historySyncStateClient.saveCursor(candidate, for: conversationID)
                            conversationEventLogger.info(
                                "conversation_item_ack_cursor_advanced",
                                metadata: [
                                    "conversationId": .string(conversationID.uuidString.lowercased()),
                                    "messageId": .string(candidate.lastMessageID?.uuidString.lowercased() ?? "")
                                ]
                            )
                        } catch {
                            conversationEventLogger.error(
                                "conversation_item_ack_cursor_advance_failed",
                                metadata: [
                                    "conversationId": .string(conversationID.uuidString.lowercased()),
                                    "messageId": .string(candidate.lastMessageID?.uuidString.lowercased() ?? ""),
                                    "error": .string(String(describing: error))
                                ]
                            )
                        }
                    }
                )
                return .merge(ackEffects)
            }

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
                state.presentedAppError = nil
                state.activeToolDisplayNames = []
            }
            return .none

        case let .responseCompleted(response):
            if state.activeConversationId == response.conversationID {
                state.presentedError = nil
                state.presentedAppError = nil
                state.isFlushInFlight = false
                state.activeToolDisplayNames = []
            }
            var effects: [Effect<Action>] = []
            if state.activeConversationId == response.conversationID,
               state.historyPhase == .idle,
               state.isFlushInFlight == false {
                effects.append(.send(.requestHistorySync))
            }
            return effects.isEmpty ? .none : .merge(effects)

        case let .responseFailed(response):
            if state.activeConversationId == response.conversationID {
                let appError = AppError.from(realtimePayload: response.error)
                state.presentedAppError = appError
                state.presentedError = payloadCarriesTypedAppError(response.error)
                    ? appError.userFacingMessage
                    : errorMessage(response.error)
                state.isFlushInFlight = false
                state.activeToolDisplayNames = []
            }
            var effects: [Effect<Action>] = []
            if state.activeConversationId == response.conversationID,
               state.historyPhase == .idle,
               state.isFlushInFlight == false {
                effects.append(.send(.requestHistorySync))
            }
            return effects.isEmpty ? .none : .merge(effects)

        case let .responseCancelled(response):
            if state.activeConversationId == response.conversationID {
                state.presentedError = nil
                state.presentedAppError = nil
                state.isFlushInFlight = false
                state.activeToolDisplayNames = []
            }
            var effects: [Effect<Action>] = []
            if state.activeConversationId == response.conversationID,
               state.historyPhase == .idle,
               state.isFlushInFlight == false {
                effects.append(.send(.requestHistorySync))
            }
            return effects.isEmpty ? .none : .merge(effects)

        case .conversationListResponse,
             .providerTagsResponse,
             .toolsSkipped,
             .unknown:
            return .none
        }
    }
}

private func payloadCarriesTypedAppError(_ payload: RealtimeErrorPayload) -> Bool {
    guard let stableCode = payload.details["app_error_code"]?.trimmingCharacters(in: .whitespacesAndNewlines),
          stableCode.isEmpty == false else {
        return false
    }
    return AppErrorCode(stableCode: stableCode) != nil
}
