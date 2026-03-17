import ComposableArchitecture
import Foundation
import Logging

internal extension ChatRootFeature {
    enum CancelID: Hashable {
        case historyPipeline
        case sessionState
        case conversationObservation
        case ttsSelection
    }

    func historyPipelineEffect() -> Effect<Action> {
        .run { [historyPipeline] send in
            let stream = historyPipeline.events()
            for await event in stream {
                guard Task.isCancelled == false else { break }
                await send(._historyPipelineEvent(event))
            }
        }
        .cancellable(id: CancelID.historyPipeline, cancelInFlight: true)
    }

    func sessionStateObservationEffect() -> Effect<Action> {
        .run { [capabilitySessions] send in
            let stream = capabilitySessions.observe(.llm)
            for await sessionState in stream {
                guard Task.isCancelled == false else { break }
                await send(.sessionStateUpdated(sessionState))
            }
        }
        .cancellable(id: CancelID.sessionState, cancelInFlight: true)
    }

    func ttsSelectionObservationEffect() -> Effect<Action> {
        .run { [capabilityEvents] send in
            let stream = capabilityEvents.subscribe()
            for await event in stream {
                guard Task.isCancelled == false else { break }
                guard case .roleSelectionUpdated(.tts) = event else { continue }
                await send(.speech(.stop))
                await send(.audio(.stopTapped))
            }
        }
        .cancellable(id: CancelID.ttsSelection, cancelInFlight: true)
    }

    func observeConversation(_ id: UUID?) -> Effect<Action> {
        guard let id else {
            return .cancel(id: CancelID.conversationObservation)
        }
        return .run { [conversations] send in
            let stream = await conversations.observe(id, true)
            for await snapshot in stream {
                guard Task.isCancelled == false else { break }
                await send(.conversationObservationUpdated(snapshot))
            }
        }
        .cancellable(id: CancelID.conversationObservation, cancelInFlight: true)
    }

    func handleRealtimeEvent(_ envelope: RealtimeEventEnvelope) -> Effect<Action> {
        let sessionEvent = RealtimeSessionEvent.message(envelope)
        let llmEvent = LlmSessionEvent(sessionEvent: sessionEvent)
        switch llmEvent {
        case .conversationCreated,
             .conversationUpdated,
             .conversationDeleted,
             .conversationItemAdded,
             .conversationItemUpdated,
             .responseCreated,
             .responseCompleted,
             .responseFailed,
             .responseCancelled:
            return .send(.conversation(.sessionEvent(llmEvent)))

        case .conversationListResponse(let response):
            return .merge(
                importConversationsEffect(response),
                handleConversationListResponse(response)
            )

        case .connected,
             .disconnected,
             .providerTagsResponse,
             .toolsSkipped,
             .unknown:
            return .none

        case let .error(payload):
            if let action = titleRegenerationFailureAction(from: payload) {
                return .send(action)
            }
            return .none
        }
    }
}

private extension ChatRootFeature {
    func titleRegenerationFailureAction(from payload: RealtimeErrorPayload) -> Action? {
        guard let appError = payload.appError else { return nil }
        switch appError.code {
        case .server(.titleGenerationInFlight), .server(.titleGenerationSkipped):
            guard let rawConversationID = payload.details["conversation_id"],
                  let conversationID = UUID(uuidString: rawConversationID)
            else {
                return nil
            }
            return .list(
                .titleRegenerationFailed(
                    id: conversationID,
                    message: appError.userFacingMessage
                )
            )
        default:
            return nil
        }
    }
}

extension ChatRootFeature {
    func importConversationsEffect(_ response: ConversationListResponseEvent) -> Effect<Action> {
        .run { [conversations] _ in
            do {
                try await conversations.importConversations(response.conversations)
            } catch {
                Self.logger.error(
                    "conversation_list_import_failed",
                    metadata: [
                        "requestId": .string(response.request_id.uuidString),
                        "error": .string(String(describing: error))
                    ]
                )
            }
        }
    }

    func handleConversationListResponse(_ response: ConversationListResponseEvent) -> Effect<Action> {
        .send(
            .list(
                .listResponse(
                    ChatListFeature.ConversationListResponse(
                        requestId: response.request_id,
                        conversations: response.conversations
                    )
                )
            )
        )
    }
}
