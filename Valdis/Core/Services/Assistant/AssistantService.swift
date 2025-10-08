//
//  AssistantService.swift
//  Valdis
//
//  Created by super on 21.09.2025.
//

import Combine
import Foundation

@MainActor
final class AssistantService: ObservableObject {
    enum State: Equatable {
        case initial
        case idle
        case speaking
        case cancelling
        case error(String)
    }

    struct ActiveResponse {
        let responseId: String
        let assistantMessageId: UUID
    }

    @Published private(set) var state: State = .initial
    @Published private(set) var currentConversationId: UUID?
    @Published private(set) var messages: [MessageSnapshot] = []

    private let agent: RealtimeAgent

    private var activeResponse: ActiveResponse?
    private var pendingHistoryRequestId: UUID?
    private var responseConversation: [String: UUID] = [:]

    init(
        selection _: SelectionContext,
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
        guard id != currentConversationId else { return }

        activeResponse = nil
        messages = []
        currentConversationId = id

        if let id {
            state = .idle
            subscribe(to: id, after: nil)
            requestHistory(for: id)
        } else {
            state = .idle
            sendSessionUpdate(conversationId: nil, after: nil)
        }
    }

    func sendText(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        guard !isResponding else { return }

        let messageId = UUID()
        state = .speaking

        let event = MessageSendEvent(
            conversation_id: currentConversationId,
            message_id: messageId,
            text: trimmed
        )
        agent.send(event: event)
    }

    func cancel() {
        guard let active = activeResponse else { return }
        agent.send(event: ResponseCancelEvent(response_id: active.responseId))
        activeResponse = nil
        state = .idle
    }

    var isResponding: Bool {
        switch state {
        case .speaking, .cancelling:
            return true
        case .initial, .idle, .error:
            return false
        }
    }

    var canCancel: Bool {
        activeResponse != nil
    }

    private func requestHistory(for conversationId: UUID) {
        let requestId = UUID()
        pendingHistoryRequestId = requestId
        let event = ConversationHistoryRequestEvent(
            request_id: requestId,
            conversation_id: conversationId
        )
        agent.send(event: event)
    }

    private func subscribe(to conversationId: UUID, after messageId: UUID?) {
        sendSessionUpdate(conversationId: conversationId, after: messageId)
    }

    private func sendSessionUpdate(conversationId: UUID?, after: UUID?) {
        let event = SessionUpdateEvent(
            conversation_id: conversationId,
            after_message_id: after
        )
        agent.send(event: event)
    }

    private func handle(event: RealtimeEvent) {
        switch type(of: event).eventType {
        case .conversationCreated:
            guard let created = event as? ConversationCreatedEvent else { return }
            currentConversationId = created.conversation_id
            state = .speaking
            subscribe(to: created.conversation_id, after: nil)
            requestHistory(for: created.conversation_id)
        case .conversationHistoryResult:
            guard let result = event as? ConversationHistoryResultEvent else { return }
            guard result.request_id == pendingHistoryRequestId else { return }
            guard result.conversation_id == currentConversationId else { return }
            pendingHistoryRequestId = nil
            messages = result.messages
                .map { $0.toSnapshot() }
                .sorted(by: Self.compareMessages)
            if let lastId = messages.last?.id {
                subscribe(to: result.conversation_id, after: lastId)
            }
            if state == .initial { state = .idle }
        case .messageCreated:
            guard let created = event as? MessageCreatedEvent else { return }
            guard created.conversation_id == currentConversationId else { return }
            upsertMessage(created.message.toSnapshot())
        case .messageUpdated:
            guard let updated = event as? MessageUpdatedEvent else { return }
            guard updated.conversation_id == currentConversationId else { return }
            let message = updated.message.toSnapshot()
            upsertMessage(message)
            if message.role == .assistant, let active = activeResponse, active.assistantMessageId == message.id {
                switch message.state {
                case .complete:
                    activeResponse = nil
                    state = .idle
                case .cancelled:
                    activeResponse = nil
                    state = .idle
                case .error:
                    activeResponse = nil
                    state = .error("Assistant run failed")
                case .streaming:
                    break
                }
            }
        case .responseStarted:
            guard let started = event as? ResponseStartedEvent else { return }
            responseConversation[started.response_id] = started.conversation_id
            if started.conversation_id == currentConversationId {
                activeResponse = ActiveResponse(
                    responseId: started.response_id,
                    assistantMessageId: started.assistant_message_id
                )
                state = .speaking
            }
        case .responseOutputText:
            guard let output = event as? ResponseOutputTextEvent else { return }
            guard let conversationId = responseConversation[output.response_id], conversationId == currentConversationId else {
                return
            }
            guard let active = activeResponse, active.responseId == output.response_id else { return }
            updateAssistantMessageText(messageId: active.assistantMessageId, text: output.text)
        case .responseCompleted:
            guard let completed = event as? ResponseCompletedEvent else { return }
            guard let conversationId = responseConversation[completed.response_id] else { return }
            responseConversation.removeValue(forKey: completed.response_id)
            if conversationId == currentConversationId, let active = activeResponse, active.responseId == completed.response_id {
                activeResponse = nil
                state = .idle
            }
        case .responseCancelled:
            guard let cancelled = event as? ResponseCancelledEvent else { return }
            responseConversation.removeValue(forKey: cancelled.response_id)
        case .responseError:
            guard let error = event as? ResponseErrorEvent else { return }
            responseConversation.removeValue(forKey: error.response_id)
            if let active = activeResponse, active.responseId == error.response_id {
                activeResponse = nil
                state = .error("Assistant run failed")
            }
        case .error:
            guard let err = event as? ErrorEvent else { return }
            state = .error(err.humanMessage())
        default:
            break
        }
    }

    private func upsertMessage(_ message: MessageSnapshot) {
        if let index = messages.firstIndex(where: { $0.id == message.id }) {
            messages[index] = message
        } else {
            messages.append(message)
        }
        messages.sort(by: Self.compareMessages)
    }

    private func updateAssistantMessageText(messageId: UUID, text: String) {
        guard let index = messages.firstIndex(where: { $0.id == messageId }) else { return }
        let original = messages[index]
        messages[index] = MessageSnapshot(
            id: original.id,
            conversationId: original.conversationId,
            role: original.role,
            text: text,
            state: original.state,
            createdAt: original.createdAt,
            updatedAt: Date()
        )
    }

    private static func compareMessages(_ lhs: MessageSnapshot, _ rhs: MessageSnapshot) -> Bool {
        if lhs.createdAt == rhs.createdAt {
            return lhs.id.uuidString < rhs.id.uuidString
        }
        return lhs.createdAt < rhs.createdAt
    }
}
