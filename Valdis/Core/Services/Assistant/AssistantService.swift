import Combine
import Foundation

@MainActor
final class AssistantService: ObservableObject {
    enum State: Equatable {
        case idle
        case speaking
        case cancelling
        case error(String)
    }

    @Published private(set) var state: State = .idle
    @Published private(set) var activeConversationId: UUID?
    @Published private(set) var messages: [ChatMessage] = []

    private let agent: RealtimeAgent

    private var responseIndex: [String: (conversationId: UUID, assistantMessageId: UUID)] = [:]
    private var subscribedConversationId: UUID?
    private var currentHistoryRequestId: String?
    private var pendingHistoryConversationId: UUID?

    init(
        agent: RealtimeAgent
    ) {
        self.agent = agent

        agent.onEvent = { [weak self] event in
            Task { @MainActor in
                self?.handle(event: event)
            }
        }
        agent.onClose = { [weak self] in
            Task { @MainActor in
                self?.state = .idle
            }
        }
    }

    func setConversationId(_ id: UUID?) {
        guard id != activeConversationId else { return }
        if subscribedConversationId != nil {
            agent.send(event: SessionUpdateEvent(conversation_id: nil, after_message_id: nil))
            subscribedConversationId = nil
        }

        activeConversationId = id
        messages = []
        state = .idle
        currentHistoryRequestId = nil
        pendingHistoryConversationId = id

        guard let id else { return }
        let requestId = UUID().uuidString
        currentHistoryRequestId = requestId
        let request = ConversationHistoryRequestEvent(request_id: requestId, conversation_id: id)
        agent.send(event: request)
    }

    func sendText(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        switch state {
        case .speaking, .cancelling:
            return
        case .idle, .error:
            break
        }

        let messageId = UUID()
        let payload: MessageSendEvent
        if let conversationId = activeConversationId {
            payload = MessageSendEvent(
                conversation_id: conversationId,
                message_id: messageId,
                text: trimmed
            )
        } else {
            payload = MessageSendEvent(
                conversation_id: nil,
                message_id: messageId,
                text: trimmed
            )
        }

        agent.send(event: payload)
        state = .speaking
    }

    func cancel() {
        guard case let .speaking = state else { return }
        guard let responseId = activeResponseId() else { return }
        state = .cancelling
        agent.send(event: ResponseCancelEvent(response_id: responseId))
    }

    private func handle(event: RealtimeEvent) {
        switch type(of: event).eventType {
        case .conversationCreated:
            if let payload = event as? ConversationCreatedEvent {
                handleConversationCreated(payload)
            }
        case .conversationHistoryResult:
            if let payload = event as? ConversationHistoryResultEvent {
                handleHistoryResult(payload)
            }
        case .messageCreated:
            if let payload = event as? MessageCreatedEvent {
                apply(message: payload.message)
            }
        case .messageUpdated:
            if let payload = event as? MessageUpdatedEvent {
                apply(message: payload.message)
            }
        case .responseStarted:
            if let payload = event as? ResponseStartedEvent {
                handleResponseStarted(payload)
            }
        case .responseOutputText:
            if let payload = event as? ResponseOutputTextEvent {
                handleResponseOutput(payload)
            }
        case .responseCompleted:
            if let payload = event as? ResponseCompletedEvent {
                handleResponseCompleted(payload)
            }
        case .responseError:
            if let payload = event as? ResponseErrorEvent {
                handleResponseError(payload)
            }
        case .error:
            if let payload = event as? ErrorEvent {
                state = .error(payload.humanMessage())
            }
        default:
            break
        }
    }

    private func handleConversationCreated(_ event: ConversationCreatedEvent) {
        activeConversationId = event.conversation_id
        messages = []
        let requestId = UUID().uuidString
        currentHistoryRequestId = requestId
        pendingHistoryConversationId = event.conversation_id
        let request = ConversationHistoryRequestEvent(request_id: requestId, conversation_id: event.conversation_id)
        agent.send(event: request)
    }

    private func handleHistoryResult(_ event: ConversationHistoryResultEvent) {
        guard event.request_id == currentHistoryRequestId else { return }
        guard event.conversation_id == pendingHistoryConversationId else { return }
        guard event.conversation_id == activeConversationId else { return }

        messages = event.messages.map(ChatMessage.init)
        let lastId = messages.last?.id
        let update = SessionUpdateEvent(
            conversation_id: event.conversation_id,
            after_message_id: lastId
        )
        agent.send(event: update)
        subscribedConversationId = event.conversation_id
        currentHistoryRequestId = nil
        pendingHistoryConversationId = nil
    }

    private func handleResponseStarted(_ event: ResponseStartedEvent) {
        responseIndex[event.response_id] = (
            conversationId: event.conversation_id,
            assistantMessageId: event.assistant_message_id
        )
        if event.conversation_id == activeConversationId {
            state = .speaking
        }
    }

    private func handleResponseOutput(_ event: ResponseOutputTextEvent) {
        guard let info = responseIndex[event.response_id] else { return }
        guard info.conversationId == activeConversationId else { return }
        if let index = messages.firstIndex(where: { $0.id == info.assistantMessageId }) {
            messages[index].text = event.text
            messages[index].state = .streaming
            messages[index].updatedAt = Date()
        }
    }

    private func handleResponseCompleted(_ event: ResponseCompletedEvent) {
        guard let info = responseIndex.removeValue(forKey: event.response_id) else { return }
        if info.conversationId == activeConversationId {
            state = .idle
        }
    }

    private func handleResponseError(_ event: ResponseErrorEvent) {
        guard let info = responseIndex.removeValue(forKey: event.response_id) else { return }
        if info.conversationId == activeConversationId {
            let messageState = messages.first(where: { $0.id == info.assistantMessageId })?.state
            if messageState == .cancelled {
                state = .idle
            } else {
                state = .error("Assistant run failed")
            }
        }
    }

    private func apply(message dto: MessageDTO) {
        let message = ChatMessage(dto: dto)
        guard message.conversationId == activeConversationId else { return }
        if let index = messages.firstIndex(where: { $0.id == message.id }) {
            messages[index] = message
        } else {
            messages.append(message)
            messages.sort { lhs, rhs in
                if lhs.createdAt == rhs.createdAt {
                    return lhs.id.uuidString < rhs.id.uuidString
                }
                return lhs.createdAt < rhs.createdAt
            }
        }
    }

    private func activeResponseId() -> String? {
        responseIndex.first { key, value in
            value.conversationId == activeConversationId
        }?.key
    }
}
