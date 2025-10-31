import Foundation

enum LlmSessionEvent: Equatable, Sendable {
    case connected
    case disconnected(ServerBackedSessionDisconnection)
    case error(ServerBackedErrorEvent)
    case conversationCreated(ServerBackedConversationCreatedEvent)
    case conversationUpdated(ServerBackedConversationUpdatedEvent)
    case conversationDeleted(ServerBackedConversationDeletedEvent)
    case providerTagsResponse(ServerBackedProviderTagsResponseEvent)
    case conversationItemAdded(ServerBackedLLMMessageCreatedEvent)
    case responseCreated(ServerBackedLLMResponseCreatedEvent)
    case responseCompleted(ServerBackedLLMResponseCompletedEvent)
    case responseFailed(ServerBackedLLMResponseFailedEvent)
    case responseCancelled(ServerBackedLLMResponseCancelledEvent)
    case unknown(ServerBackedUnknownEvent)
}

extension LlmSessionEvent {
    init(sessionEvent: ServerBackedSessionEvent) {
        switch sessionEvent {
        case .connected:
            self = .connected

        case let .disconnected(disconnection):
            self = .disconnected(disconnection)

        case let .failure(failure):
            self = .error(failure.error)

        case let .message(message):
            switch message {
            case let .error(error):
                self = .error(error)

            case let .conversationCreated(created):
                self = .conversationCreated(created)

            case let .conversationUpdated(updated):
                self = .conversationUpdated(updated)

            case let .conversationDeleted(deleted):
                self = .conversationDeleted(deleted)

            case let .providerTagsResponse(response):
                self = .providerTagsResponse(response)

            case let .llm(llm):
                switch llm {
                case let .messageCreated(payload):
                    self = .conversationItemAdded(payload)

                case let .responseCreated(payload):
                    self = .responseCreated(payload)

                case let .responseCompleted(payload):
                    self = .responseCompleted(payload)

                case let .responseFailed(payload):
                    self = .responseFailed(payload)

                case let .responseCancelled(payload):
                    self = .responseCancelled(payload)
                }

            case let .command(envelope):
                self = .unknown(
                    ServerBackedUnknownEvent(kind: envelope.type.rawValue, payload: envelope.payload)
                )

            case let .unknown(unknown):
                self = .unknown(unknown)
            }
        }
    }
}
