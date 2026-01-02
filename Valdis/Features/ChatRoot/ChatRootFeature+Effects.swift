import ComposableArchitecture
import Foundation
import Logging

internal extension ChatRootFeature {
    enum CancelID: Hashable {
        case historyPipeline
        case sessionState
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

    func handleRealtimeEvent(_ envelope: RealtimeEventEnvelope) -> Effect<Action> {
        if envelope.type == .conversationTitleRegenerateFailed,
           let event = envelope.decode(ConversationTitleRegenerateFailedEvent.self) {
            return .send(
                .list(
                    .titleRegenerationFailed(
                        id: event.conversation_id,
                        message: event.message
                    )
                )
            )
        }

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
             .error,
             .providerTagsResponse,
             .unknown:
            return .none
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
