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
        case idle
        case loading
        case error(String)
    }

    @Published private(set) var state: State = .idle
    @Published private(set) var currentConversationId: UUID?
    @Published private(set) var messages: [MessageSnapshot] = []

    private let agent: RealtimeAgent

    private enum AwaitingKey: Hashable {
        case existing(UUID)
        case newConversation
    }

    @Published private var awaitingResponseKeys: Set<AwaitingKey> = []
    private var awaitingResponseTimeoutTask: Task<Void, Never>?
    private var pendingHistoryRequestId: UUID?
    private struct RequestContext {
        var conversationId: UUID?
        let userMessageId: UUID
        let assistantMessageId: UUID
        let userText: String
    }
    private var requestContextsByResponseId: [String: RequestContext] = [:]
    private var requestResponseIdsByAssistantId: [UUID: String] = [:]
    /// Maps a response id to the conversation it belongs to so we can resolve cancel events.
    private var responseConversation: [String: UUID] = [:]
    /// Maps a response id to the assistant message streaming that response for quick lookups.
    private var responseAssistantMessages: [String: UUID] = [:]
    /// Reverse lookup to find the active response id for a given assistant message id.
    private var assistantMessageResponses: [UUID: String] = [:]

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
                self?.clearAllAwaitingResponses()
                self?.state = .idle
                self?.responseConversation.removeAll()
                self?.responseAssistantMessages.removeAll()
                self?.assistantMessageResponses.removeAll()
                self?.requestContextsByResponseId.removeAll()
                self?.requestResponseIdsByAssistantId.removeAll()
            }
        }
    }

    func setConversationId(_ id: UUID?) {
        guard id != currentConversationId else { return }

        clearAllAwaitingResponses()
        cancelAwaitingTimeout()
        messages = []
        currentConversationId = id
        responseConversation.removeAll()
        responseAssistantMessages.removeAll()
        assistantMessageResponses.removeAll()
        requestContextsByResponseId.removeAll()
        requestResponseIdsByAssistantId.removeAll()

        if let id {
            state = .loading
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

        let userMessageId = UUID()
        let assistantMessageId = UUID()
        let responseId = UUID().uuidString
        let now = Date()
        let assistantCreatedAt = now.addingTimeInterval(0.001)
        let conversationId = currentConversationId
        let snapshotConversationId = conversationId ?? .null

        let userSnapshot = MessageSnapshot(
            id: userMessageId,
            conversationId: snapshotConversationId,
            role: .user,
            text: trimmed,
            state: .complete,
            createdAt: now,
            updatedAt: now,
            error: nil
        )
        let assistantSnapshot = MessageSnapshot(
            id: assistantMessageId,
            conversationId: snapshotConversationId,
            role: .assistant,
            text: "",
            state: .streaming,
            createdAt: assistantCreatedAt,
            updatedAt: assistantCreatedAt,
            error: nil
        )

        upsertMessage(userSnapshot)
        upsertMessage(assistantSnapshot)

        markAwaitingResponse(for: conversationId)
        scheduleAwaitingTimeout(for: conversationId)

        if let conversationId {
            responseConversation[responseId] = conversationId
        }
        responseAssistantMessages[responseId] = assistantMessageId
        assistantMessageResponses[assistantMessageId] = responseId

        requestContextsByResponseId[responseId] = RequestContext(
            conversationId: conversationId,
            userMessageId: userMessageId,
            assistantMessageId: assistantMessageId,
            userText: trimmed
        )
        requestResponseIdsByAssistantId[assistantMessageId] = responseId

        let event = MessageSendEvent(
            conversation_id: conversationId,
            message_id: userMessageId,
            assistant_message_id: assistantMessageId,
            response_id: responseId,
            text: trimmed
        )
        agent.send(event: event)
    }

    func cancel() {
        cancelAwaitingTimeout()

        let assistantId = currentStreamingAssistantMessageId
            ?? currentConversationResponseId.flatMap { responseAssistantMessages[$0] }

        guard let assistantId else {
            if isAwaitingResponse {
                clearAwaitingResponse(for: currentConversationId)
            }
            return
        }

        let responseId = requestResponseIdsByAssistantId[assistantId]
            ?? assistantMessageResponses[assistantId]
            ?? currentConversationResponseId

        guard let responseId else {
            clearAwaitingResponse(for: currentConversationId)
            return
        }

        updateAssistantMessageState(messageId: assistantId, state: .cancelled)
        clearAwaitingResponse(for: currentConversationId)
        agent.send(event: ResponseCancelEvent(response_id: responseId))

        requestContextsByResponseId.removeValue(forKey: responseId)
        requestResponseIdsByAssistantId.removeValue(forKey: assistantId)
    }


    func retry(assistantMessageId: UUID) {
        guard !isResponding else { return }
        guard let responseId = requestResponseIdsByAssistantId[assistantMessageId],
              var context = requestContextsByResponseId[responseId] else { return }

        let conversationId = context.conversationId ?? currentConversationId
        guard let conversationId, conversationId == currentConversationId else { return }

        context.conversationId = conversationId
        requestContextsByResponseId[responseId] = context

        let now = Date()
        updateAssistantMessageState(messageId: assistantMessageId, state: .streaming, error: nil)
        if let index = messages.firstIndex(where: { $0.id == context.userMessageId }) {
            let original = messages[index]
            messages[index] = MessageSnapshot(
                id: original.id,
                conversationId: original.conversationId,
                role: original.role,
                text: original.text,
                state: original.state,
                createdAt: original.createdAt,
                updatedAt: now,
                error: original.error
            )
        }

        responseConversation[responseId] = conversationId
        responseAssistantMessages[responseId] = assistantMessageId
        assistantMessageResponses[assistantMessageId] = responseId

        markAwaitingResponse(for: conversationId)
        scheduleAwaitingTimeout(for: conversationId)

        let event = MessageSendEvent(
            conversation_id: conversationId,
            message_id: context.userMessageId,
            assistant_message_id: assistantMessageId,
            response_id: responseId,
            text: context.userText
        )
        agent.send(event: event)
    }

    var isResponding: Bool {
        isAwaitingResponse || latestAssistantMessageIsStreaming
    }

    var canCancel: Bool {
        isAwaitingResponse || latestAssistantMessageIsStreaming || currentConversationResponseId != nil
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
            for (responseId, context) in requestContextsByResponseId where context.conversationId == nil {
                var updated = context
                updated.conversationId = created.conversation_id
                requestContextsByResponseId[responseId] = updated
                responseConversation[responseId] = created.conversation_id
            }
            if awaitingResponseKeys.contains(.newConversation) {
                awaitingResponseKeys.remove(.newConversation)
                awaitingResponseKeys.insert(.existing(created.conversation_id))
                scheduleAwaitingTimeout(for: created.conversation_id)
            }
            state = .loading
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
            state = .idle
        case .messageCreated:
            guard let created = event as? MessageCreatedEvent else { return }
            guard created.conversation_id == currentConversationId else { return }
            upsertMessage(created.message.toSnapshot())
        case .messageUpdated:
            guard let updated = event as? MessageUpdatedEvent else { return }
            guard updated.conversation_id == currentConversationId else { return }
            let message = updated.message.toSnapshot()
            upsertMessage(message)
            if message.role == .assistant {
                switch message.state {
                case .streaming:
                    clearAwaitingResponse(for: message.conversationId)
                    cancelAwaitingTimeout()
                case .complete, .cancelled, .error:
                    clearAwaitingResponse(for: message.conversationId)
                    cancelAwaitingTimeout()
                }
            }
        case .responseStarted:
            guard let started = event as? ResponseStartedEvent else { return }
            responseConversation[started.response_id] = started.conversation_id
            responseAssistantMessages[started.response_id] = started.assistant_message_id
            assistantMessageResponses[started.assistant_message_id] = started.response_id
            requestResponseIdsByAssistantId[started.assistant_message_id] = started.response_id
            if var context = requestContextsByResponseId[started.response_id] {
                context.conversationId = started.conversation_id
                requestContextsByResponseId[started.response_id] = context
            }
            if started.conversation_id == currentConversationId {
                clearAwaitingResponse(for: started.conversation_id)
                cancelAwaitingTimeout()
            }
        case .responseOutputText:
            guard let output = event as? ResponseOutputTextEvent else { return }
            guard let conversationId = responseConversation[output.response_id], conversationId == currentConversationId else {
                return
            }
            guard let messageId = responseAssistantMessages[output.response_id] else { return }
            updateAssistantMessageText(messageId: messageId, text: output.text)
        case .responseCompleted:
            guard let completed = event as? ResponseCompletedEvent else { return }
            guard let conversationId = responseConversation[completed.response_id] else { return }
            responseConversation.removeValue(forKey: completed.response_id)
            if let messageId = responseAssistantMessages.removeValue(forKey: completed.response_id) {
                assistantMessageResponses.removeValue(forKey: messageId)
            }
            clearRequestContext(forResponseId: completed.response_id)
            if conversationId == currentConversationId {
                clearAwaitingResponse(for: conversationId)
                cancelAwaitingTimeout()
            }
        case .responseCancelled:
            guard let cancelled = event as? ResponseCancelledEvent else { return }
            let conversationId = responseConversation[cancelled.response_id]
            responseConversation.removeValue(forKey: cancelled.response_id)
            if let messageId = responseAssistantMessages.removeValue(forKey: cancelled.response_id) {
                assistantMessageResponses.removeValue(forKey: messageId)
            }
            clearRequestContext(forResponseId: cancelled.response_id)
            if conversationId == currentConversationId {
                clearAwaitingResponse(for: conversationId)
                cancelAwaitingTimeout()
            }
        case .responseError:
            guard let error = event as? ResponseErrorEvent else { return }
            let conversationId = responseConversation[error.response_id]
            responseConversation.removeValue(forKey: error.response_id)
            if let messageId = responseAssistantMessages.removeValue(forKey: error.response_id) {
                assistantMessageResponses.removeValue(forKey: messageId)
                if conversationId == currentConversationId {
                    applyError(payload: error.error, to: messageId)
                }
            }
            if let conversationId, var context = requestContextsByResponseId[error.response_id] {
                context.conversationId = conversationId
                requestContextsByResponseId[error.response_id] = context
            }
            if conversationId == currentConversationId {
                clearAwaitingResponse(for: conversationId)
                cancelAwaitingTimeout()
            }
        case .error:
            guard let err = event as? ErrorEvent else { return }
            if state == .loading {
                clearAllAwaitingResponses()
                state = .error(err.error.humanMessage())
            }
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
            updatedAt: Date(),
            error: original.error
        )
    }

    private func updateAssistantMessageState(messageId: UUID, state: MessageState, text: String? = nil, error: MessageError? = nil) {
        guard let index = messages.firstIndex(where: { $0.id == messageId }) else { return }
        let original = messages[index]
        messages[index] = MessageSnapshot(
            id: original.id,
            conversationId: original.conversationId,
            role: original.role,
            text: text ?? original.text,
            state: state,
            createdAt: original.createdAt,
            updatedAt: Date(),
            error: error
        )
    }

    private func clearRequestContext(forResponseId responseId: String) {
        guard let context = requestContextsByResponseId.removeValue(forKey: responseId) else { return }
        requestResponseIdsByAssistantId.removeValue(forKey: context.assistantMessageId)
    }

    private func applyError(payload: RealtimeErrorPayload, to messageId: UUID) {
        guard let index = messages.firstIndex(where: { $0.id == messageId }) else { return }
        let original = messages[index]
        let error = MessageError(message: payload.message, details: payload.details)
        messages[index] = MessageSnapshot(
            id: original.id,
            conversationId: original.conversationId,
            role: original.role,
            text: original.text,
            state: .error,
            createdAt: original.createdAt,
            updatedAt: Date(),
            error: error
        )
    }

    private var latestAssistantMessage: MessageSnapshot? {
        messages.last(where: { $0.role == .assistant })
    }

    private var latestAssistantMessageIsStreaming: Bool {
        latestAssistantMessage?.state == .streaming
    }

    private var currentStreamingAssistantMessageId: UUID? {
        guard let message = latestAssistantMessage, message.state == .streaming else { return nil }
        return message.id
    }

    private var currentStreamingResponseId: String? {
        guard let messageId = currentStreamingAssistantMessageId else { return nil }
        return assistantMessageResponses[messageId]
    }

    private var currentConversationResponseId: String? {
        guard let conversationId = currentConversationId else { return nil }
        return responseConversation.first(where: { $0.value == conversationId })?.key
    }

    private func scheduleAwaitingTimeout(for conversationId: UUID?) {
        awaitingResponseTimeoutTask?.cancel()
        awaitingResponseTimeoutTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 5 * 1_000_000_000)
            await MainActor.run {
                guard let self else { return }
                let key = self.awaitingKey(for: conversationId)
                guard self.awaitingResponseKeys.contains(key) else { return }
                if let assistantId = self.currentStreamingAssistantMessageId {
                    let error = MessageError(message: "Request timed out", details: [:])
                    self.updateAssistantMessageState(messageId: assistantId, state: .error, error: error)
                }
                self.clearAwaitingResponse(for: conversationId)
                self.awaitingResponseTimeoutTask = nil
            }
        }
    }

    private func cancelAwaitingTimeout() {
        awaitingResponseTimeoutTask?.cancel()
        awaitingResponseTimeoutTask = nil
    }

    private func markAwaitingResponse(for conversationId: UUID?) {
        awaitingResponseKeys.insert(awaitingKey(for: conversationId))
    }

    private func clearAwaitingResponse(for conversationId: UUID?) {
        awaitingResponseKeys.remove(awaitingKey(for: conversationId))
    }

    private func clearAllAwaitingResponses() {
        awaitingResponseKeys.removeAll()
    }

    private func awaitingKey(for conversationId: UUID?) -> AwaitingKey {
        if let conversationId {
            return .existing(conversationId)
        }
        return .newConversation
    }

    var isAwaitingResponse: Bool {
        awaitingResponseKeys.contains(awaitingKey(for: currentConversationId))
    }

    private static func compareMessages(_ lhs: MessageSnapshot, _ rhs: MessageSnapshot) -> Bool {
        if lhs.createdAt == rhs.createdAt {
            return lhs.id.uuidString < rhs.id.uuidString
        }
        return lhs.createdAt < rhs.createdAt
    }
}
