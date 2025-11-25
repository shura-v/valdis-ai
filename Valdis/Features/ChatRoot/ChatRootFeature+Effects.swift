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

        case .connected,
             .disconnected,
             .error,
             .providerTagsResponse,
             .unknown:
            return .none
        }
    }
}
