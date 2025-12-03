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
            state.isHistoryTransportBlocked = false
            state.isHistoryManualRetryInFlight = false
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
            state.isHistoryManualRetryInFlight = false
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

        case .conversationListResponse,
             .providerTagsResponse,
             .unknown:
            return .none
        }
    }
}
