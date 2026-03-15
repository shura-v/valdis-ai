import Foundation

enum LlmSessionEvent: Equatable, Sendable {
    case connected
    case disconnected(RealtimeSessionDisconnection)
    case error(RealtimeErrorPayload)
    case conversationCreated(ConversationCreatedEvent)
    case conversationUpdated(ConversationUpdatedEvent)
    case conversationDeleted(ConversationDeletedEvent)
    case conversationListResponse(ConversationListResponseEvent)
    case providerTagsResponse(ProviderTagsResponseEvent)
    case conversationItemAdded(ConversationItemAddedEvent)
    case conversationItemUpdated(ConversationItemUpdatedEvent)
    case responseCreated(ConversationResponseCreatedEvent)
    case responseCompleted(ConversationResponseCompletedEvent)
    case responseFailed(ConversationResponseFailedEvent)
    case responseCancelled(ConversationResponseCancelledEvent)
    case toolsSkipped(ConversationToolsSkipEvent)
    case unknown(RealtimeEventEnvelope)
}

extension LlmSessionEvent {
    init(sessionEvent: RealtimeSessionEvent) {
        switch sessionEvent {
        case .connected:
            self = .connected

        case let .disconnected(disconnection):
            self = .disconnected(disconnection)

        case let .failure(failure):
            self = .error(failure.error)

        case let .message(envelope):
            self = LlmSessionEvent(envelope: envelope)
        }
    }

    private init(envelope: RealtimeEventEnvelope) {
        switch envelope.type {
        case .error:
            if let event = envelope.decode(ErrorEvent.self) {
                self = .error(event.error)
                return
            }

        case .conversationCreated:
            if let event = envelope.decode(ConversationCreatedEvent.self) {
                self = .conversationCreated(event)
                return
            }

        case .conversationUpdated:
            if let event = envelope.decode(ConversationUpdatedEvent.self) {
                self = .conversationUpdated(event)
                return
            }

        case .conversationDeleted:
            if let event = envelope.decode(ConversationDeletedEvent.self) {
                self = .conversationDeleted(event)
                return
            }

        case .providerTagsResponse:
            if let event = envelope.decode(ProviderTagsResponseEvent.self) {
                self = .providerTagsResponse(event)
                return
            }

        case .conversationListResponse:
            if let event = envelope.decode(ConversationListResponseEvent.self) {
                self = .conversationListResponse(event)
                return
            }

        case .conversationItemAdded:
            if let event = envelope.decode(ConversationItemAddedEvent.self) {
                self = .conversationItemAdded(event)
                return
            }

        case .conversationItemUpdated:
            if let event = envelope.decode(ConversationItemUpdatedEvent.self) {
                self = .conversationItemUpdated(event)
                return
            }

        case .conversationResponseCreated:
            if let event = envelope.decode(ConversationResponseCreatedEvent.self) {
                self = .responseCreated(event)
                return
            }

        case .conversationResponseCompleted:
            if let event = envelope.decode(ConversationResponseCompletedEvent.self) {
                self = .responseCompleted(event)
                return
            }

        case .conversationResponseFailed:
            if let event = envelope.decode(ConversationResponseFailedEvent.self) {
                self = .responseFailed(event)
                return
            }

        case .conversationResponseCancelled:
            if let event = envelope.decode(ConversationResponseCancelledEvent.self) {
                self = .responseCancelled(event)
                return
            }

        case .conversationToolsSkip:
            if let event = envelope.decode(ConversationToolsSkipEvent.self) {
                self = .toolsSkipped(event)
                return
            }

        default:
            break
        }

        self = .unknown(envelope)
    }
}
