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
    /// This service orchestrates realtime interactions for multiple conversations at once,
    /// so every piece of transient state must be scoped per conversation (e.g. stored in maps).
    enum State: Equatable {
        case idle
        case loading
        case error(String)
    }

    struct ConversationSummary: Identifiable, Equatable {
        let id: UUID
        var title: String?
        var createdAt: Date
        var lastActivityAt: Date

        init(id: UUID, title: String?, createdAt: Date, lastActivityAt: Date) {
            self.id = id
            self.title = title
            self.createdAt = createdAt
            self.lastActivityAt = lastActivityAt
        }

        init(dto: ConversationDTO) {
            self.init(
                id: dto.id,
                title: dto.title,
                createdAt: dto.created_at,
                lastActivityAt: dto.last_activity_at
            )
        }
        
        /// Возвращает отображаемый заголовок беседы
        var displayTitle: String {
            if let title = title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
                return title
            }
            return "New chat"
        }
        
        /// Возвращает заголовок с датой для списка чатов (fallback)
        var listDisplayTitle: String {
            if let title = title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
                return title
            }
            
            let formatted = Self.fallbackDateFormatter.string(from: lastActivityAt)
            return "New chat (\(formatted))"
        }
        
        private static let fallbackDateFormatter: DateFormatter = {
            let formatter = DateFormatter()
            formatter.locale = .current
            formatter.dateFormat = "d MMMM HH:mm"
            return formatter
        }()
    }

    enum ConversationListState: Equatable {
        case idle
        case loading
        case error(String)
    }

    @Published private(set) var state: State = .idle
    @Published private(set) var currentConversationId: UUID?
    @Published private(set) var messages: [MessageSnapshot] = []
    @Published private(set) var conversations: [ConversationSummary] = []
    @Published private(set) var conversationListState: ConversationListState = .idle
    
    var currentConversationTitle: String {
        guard let currentConversationId else { return "New chat" }
        return conversations.first(where: { $0.id == currentConversationId })?.displayTitle ?? "New chat"
    }

    private let agent: RealtimeAgent

    private enum AwaitingKey: Hashable {
        case existing(UUID)
        case newConversation
    }

    @Published private var awaitingResponseKeys: Set<AwaitingKey> = []
    private var awaitingResponseTimeoutTasks: [AwaitingKey: Task<Void, Never>] = [:]
    private var pendingHistoryRequestId: UUID?
    private var pendingConversationListRequestId: UUID?
    private var shouldRequestConversationListOnConnect = false
    private struct RequestContext {
        var conversationId: UUID?
        let userMessageId: UUID
        let assistantMessageId: UUID
        let userText: String
    }
    private var requestContextsByResponseId: [String: RequestContext] = [:]
    /// Maps a response id to the assistant message streaming that response for quick lookups.
    private var responseAssistantMessages: [String: UUID] = [:]
    private var hasLoadedConversationList = false
    private var conversationListTimeoutTask: Task<Void, Never>?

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
        agent.onOpen = { [weak self] in
            Task { @MainActor in
                self?.handleAgentOpened()
            }
        }
        agent.onClose = { [weak self] in
            Task { @MainActor in
                self?.clearAllAwaitingResponses()
                self?.state = .idle
                self?.responseAssistantMessages.removeAll()
                self?.requestContextsByResponseId.removeAll()
                self?.pendingConversationListRequestId = nil
                self?.conversationListState = .idle
                self?.hasLoadedConversationList = false
                self?.cancelConversationListTimeout()
                self?.shouldRequestConversationListOnConnect = false
            }
        }
    }

    func loadConversationListIfNeeded() {
        guard pendingConversationListRequestId == nil else { return }
        guard hasLoadedConversationList == false else { return }
        if agent.connectionState != .connected {
            if conversationListState == .idle {
                conversationListState = .loading
            }
            shouldRequestConversationListOnConnect = true
            return
        }
        requestConversationList()
    }

    func reloadConversationList() {
        guard pendingConversationListRequestId == nil else { return }
        if agent.connectionState != .connected {
            conversationListState = .loading
            shouldRequestConversationListOnConnect = true
            hasLoadedConversationList = false
            return
        }
        requestConversationList()
    }

    func renameConversation(_ conversationId: UUID, title: String?) {
        let normalized: String?
        if let title {
            let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
            normalized = trimmed.isEmpty ? nil : trimmed
        } else {
            normalized = nil
        }

        let event = ConversationRenameRequestEvent(conversation_id: conversationId, title: normalized)
        agent.send(event: event)
    }

    func deleteConversation(_ conversationId: UUID) {
        let event = ConversationDeleteRequestEvent(conversation_id: conversationId)
        agent.send(event: event)
    }

    func setConversationId(_ id: UUID?) {
        guard id != currentConversationId else { return }

        clearAllAwaitingResponses()
        messages = []
        currentConversationId = id
        responseAssistantMessages.removeAll()
        requestContextsByResponseId.removeAll()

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

        responseAssistantMessages[responseId] = assistantMessageId

        requestContextsByResponseId[responseId] = RequestContext(
            conversationId: conversationId,
            userMessageId: userMessageId,
            assistantMessageId: assistantMessageId,
            userText: trimmed
        )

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
        cancelAwaitingTimeout(for: currentConversationId)

        let assistantId = currentStreamingAssistantMessageId
            ?? currentConversationResponseId.flatMap { responseAssistantMessages[$0] }

        guard let assistantId else {
            if isAwaitingResponse {
                clearAwaitingResponse(for: currentConversationId)
            }
            return
        }

        let responseId = responseId(forAssistantMessage: assistantId)
            ?? currentConversationResponseId

        guard let responseId else {
            clearAwaitingResponse(for: currentConversationId)
            return
        }

        updateAssistantMessageState(messageId: assistantId, state: .cancelled)
        clearAwaitingResponse(for: currentConversationId)
        agent.send(event: ResponseCancelEvent(response_id: responseId))

        requestContextsByResponseId.removeValue(forKey: responseId)
    }


    func retry(assistantMessageId: UUID) {
        guard !isResponding else { return }
        guard let responseId = responseId(forAssistantMessage: assistantMessageId),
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

        responseAssistantMessages[responseId] = assistantMessageId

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

    private func requestConversationList() {
        shouldRequestConversationListOnConnect = false
        conversationListState = .loading
        let requestId = UUID()
        pendingConversationListRequestId = requestId
        scheduleConversationListTimeout(for: requestId)
        let event = ConversationsListRequestEvent(request_id: requestId)
        agent.send(event: event)
    }

    private func handleAgentOpened() {
        guard pendingConversationListRequestId == nil else { return }
        guard agent.connectionState == .connected else { return }
        if hasLoadedConversationList && !shouldRequestConversationListOnConnect { return }
        requestConversationList()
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
            if let dto = created.conversation {
                upsertConversation(ConversationSummary(dto: dto))
            } else if hasLoadedConversationList {
                reloadConversationList()
            }
            currentConversationId = created.conversation_id
            for (responseId, context) in requestContextsByResponseId where context.conversationId == nil {
                var updated = context
                updated.conversationId = created.conversation_id
                requestContextsByResponseId[responseId] = updated
            }
            if awaitingResponseKeys.contains(.newConversation) {
                awaitingResponseKeys.remove(.newConversation)
                cancelAwaitingTimeout(for: nil)
                awaitingResponseKeys.insert(.existing(created.conversation_id))
                scheduleAwaitingTimeout(for: created.conversation_id)
            }
            state = .loading
            subscribe(to: created.conversation_id, after: nil)
            requestHistory(for: created.conversation_id)
        case .conversationUpdated:
            guard let updated = event as? ConversationUpdatedEvent else { return }
            upsertConversation(ConversationSummary(dto: updated.conversation))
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
            markConversationActivity(
                conversationId: created.conversation_id,
                lastActivityAt: created.message.updated_at
            )
            guard created.conversation_id == currentConversationId else { return }
            upsertMessage(created.message.toSnapshot())
        case .messageUpdated:
            guard let updated = event as? MessageUpdatedEvent else { return }
            markConversationActivity(
                conversationId: updated.conversation_id,
                lastActivityAt: updated.message.updated_at
            )
            guard updated.conversation_id == currentConversationId else { return }
            let message = updated.message.toSnapshot()
            upsertMessage(message)
            if message.role == .assistant {
                switch message.state {
                case .streaming:
                    clearAwaitingResponse(for: message.conversationId)
                    cancelAwaitingTimeout(for: message.conversationId)
                case .complete, .cancelled, .error:
                    clearAwaitingResponse(for: message.conversationId)
                    cancelAwaitingTimeout(for: message.conversationId)
                }
            }
        case .conversationDeleted:
            guard let deleted = event as? ConversationDeletedEvent else { return }
            handleConversationDeleted(deleted.conversation_id)
        case .responseStarted:
            guard let started = event as? ResponseStartedEvent else { return }
            responseAssistantMessages[started.response_id] = started.assistant_message_id
            if var context = requestContextsByResponseId[started.response_id] {
                context.conversationId = started.conversation_id
                requestContextsByResponseId[started.response_id] = context
            }
            if conversationMatchesCurrent(started.conversation_id) {
                clearAwaitingResponse(for: started.conversation_id)
                cancelAwaitingTimeout(for: started.conversation_id)
            }
        case .responseOutputText:
            guard let output = event as? ResponseOutputTextEvent else { return }
            guard responseBelongsToCurrentConversation(output.response_id) else { return }
            guard let messageId = responseAssistantMessages[output.response_id] else { return }
            updateAssistantMessageText(messageId: messageId, text: output.text)
        case .responseCompleted:
            guard let completed = event as? ResponseCompletedEvent else { return }
            let conversationId = conversationId(for: completed.response_id)
            clearRequestContext(forResponseId: completed.response_id)
            if conversationMatchesCurrent(conversationId) {
                clearAwaitingResponse(for: conversationId)
                cancelAwaitingTimeout(for: conversationId)
            }
        case .responseCancelled:
            guard let cancelled = event as? ResponseCancelledEvent else { return }
            let conversationId = conversationId(for: cancelled.response_id)
            clearRequestContext(forResponseId: cancelled.response_id)
            if conversationMatchesCurrent(conversationId) {
                clearAwaitingResponse(for: conversationId)
                cancelAwaitingTimeout(for: conversationId)
            }
        case .responseError:
            guard let error = event as? ResponseErrorEvent else { return }
            let conversationId = conversationId(for: error.response_id)
            if let messageId = responseAssistantMessages.removeValue(forKey: error.response_id) {
                if conversationMatchesCurrent(conversationId) {
                    applyError(payload: error.error, to: messageId)
                }
            }
            if let conversationId, var context = requestContextsByResponseId[error.response_id] {
                context.conversationId = conversationId
                requestContextsByResponseId[error.response_id] = context
            }
            if conversationMatchesCurrent(conversationId) {
                clearAwaitingResponse(for: conversationId)
                cancelAwaitingTimeout(for: conversationId)
            }
        case .error:
            guard let err = event as? ErrorEvent else { return }
            if let requestIdString = err.error.details["request_id"],
               let requestId = UUID(uuidString: requestIdString),
               requestId == pendingConversationListRequestId,
               err.error.details["type"] == RealtimeEventType.conversationsListRequest.rawValue {
                pendingConversationListRequestId = nil
                cancelConversationListTimeout()
                conversationListState = .error(err.error.humanMessage())
                hasLoadedConversationList = false
                return
            }
            if state == .loading {
                clearAllAwaitingResponses()
                state = .error(err.error.humanMessage())
            }
        case .conversationsListResult:
            guard let result = event as? ConversationsListResultEvent else { return }
            guard result.request_id == pendingConversationListRequestId else { return }
            pendingConversationListRequestId = nil
            hasLoadedConversationList = true
            applyConversationList(result.conversations)
            cancelConversationListTimeout()
            conversationListState = .idle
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
        _ = requestContextsByResponseId.removeValue(forKey: responseId)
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
        return responseId(forAssistantMessage: messageId)
    }

    private var currentConversationResponseId: String? {
        if let conversationId = currentConversationId {
            for (responseId, messageId) in responseAssistantMessages {
                if let message = messages.first(where: { $0.id == messageId }) {
                    if message.conversationId == conversationId {
                        return responseId
                    }
                    if message.conversationId == .null,
                       let context = requestContextsByResponseId[responseId],
                       context.conversationId == conversationId {
                        return responseId
                    }
                } else if let context = requestContextsByResponseId[responseId],
                          context.conversationId == conversationId {
                    return responseId
                }
            }
        } else {
            for (responseId, messageId) in responseAssistantMessages {
                if let message = messages.first(where: { $0.id == messageId }),
                   message.conversationId == .null {
                    return responseId
                }
                if let context = requestContextsByResponseId[responseId],
                   context.conversationId == nil {
                    return responseId
                }
            }
        }
        return nil
    }

    private func scheduleAwaitingTimeout(for conversationId: UUID?) {
        let key = awaitingKey(for: conversationId)
        awaitingResponseTimeoutTasks[key]?.cancel()
        awaitingResponseTimeoutTasks[key] = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 5 * 1_000_000_000)
            await MainActor.run {
                guard let self else { return }
                guard self.awaitingResponseKeys.contains(key) else {
                    self.awaitingResponseTimeoutTasks[key] = nil
                    return
                }
                if self.conversationMatchesCurrent(conversationId),
                   let assistantId = self.currentStreamingAssistantMessageId {
                    let error = MessageError(message: "Request timed out", details: [:])
                    self.updateAssistantMessageState(messageId: assistantId, state: .error, error: error)
                }
                self.clearAwaitingResponse(for: conversationId)
                self.awaitingResponseTimeoutTasks[key] = nil
            }
        }
    }

    private func cancelAwaitingTimeout(for conversationId: UUID?) {
        let key = awaitingKey(for: conversationId)
        awaitingResponseTimeoutTasks[key]?.cancel()
        awaitingResponseTimeoutTasks[key] = nil
    }

    private func cancelAllAwaitingTimeouts() {
        awaitingResponseTimeoutTasks.values.forEach { $0.cancel() }
        awaitingResponseTimeoutTasks.removeAll()
    }

    private func markAwaitingResponse(for conversationId: UUID?) {
        awaitingResponseKeys.insert(awaitingKey(for: conversationId))
    }

    private func clearAwaitingResponse(for conversationId: UUID?) {
        awaitingResponseKeys.remove(awaitingKey(for: conversationId))
    }

    private func clearAllAwaitingResponses() {
        awaitingResponseKeys.removeAll()
        cancelAllAwaitingTimeouts()
    }

    private func awaitingKey(for conversationId: UUID?) -> AwaitingKey {
        if let conversationId, conversationId != .null {
            return .existing(conversationId)
        }
        return .newConversation
    }

    var isAwaitingResponse: Bool {
        awaitingResponseKeys.contains(awaitingKey(for: currentConversationId))
    }

    private func conversationMatchesCurrent(_ conversationId: UUID?) -> Bool {
        if let conversationId {
            if let currentConversationId {
                return conversationId == currentConversationId
            }
            return awaitingResponseKeys.contains(.newConversation)
        }
        return currentConversationId == nil
    }

    private func conversationId(for responseId: String) -> UUID? {
        if let context = requestContextsByResponseId[responseId] {
            return context.conversationId
        }
        if let messageId = responseAssistantMessages[responseId],
           let message = messages.first(where: { $0.id == messageId }),
           message.conversationId != .null {
            return message.conversationId
        }
        return nil
    }

    private func responseBelongsToCurrentConversation(_ responseId: String) -> Bool {
        if let currentConversationId {
            if let context = requestContextsByResponseId[responseId],
               context.conversationId == currentConversationId {
                return true
            }
            if let messageId = responseAssistantMessages[responseId],
               let message = messages.first(where: { $0.id == messageId }) {
                if message.conversationId == currentConversationId {
                    return true
                }
                if message.conversationId == .null,
                   let context = requestContextsByResponseId[responseId],
                   context.conversationId == currentConversationId {
                    return true
                }
            }
            return false
        } else {
            if let context = requestContextsByResponseId[responseId] {
                return context.conversationId == nil
            }
            if let messageId = responseAssistantMessages[responseId],
               let message = messages.first(where: { $0.id == messageId }) {
                return message.conversationId == .null
            }
            return false
        }
    }

    private func responseId(forAssistantMessage messageId: UUID) -> String? {
        responseAssistantMessages.first { $0.value == messageId }?.key
    }

    private static func compareMessages(_ lhs: MessageSnapshot, _ rhs: MessageSnapshot) -> Bool {
        if lhs.createdAt == rhs.createdAt {
            return lhs.id.uuidString < rhs.id.uuidString
        }
        return lhs.createdAt < rhs.createdAt
    }

    private func applyConversationList(_ items: [ConversationDTO]) {
        let summaries = items.map { ConversationSummary(dto: $0) }
        conversations = summaries.sorted(by: Self.compareConversations)
    }

    private func scheduleConversationListTimeout(for requestId: UUID) {
        conversationListTimeoutTask?.cancel()
        conversationListTimeoutTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 10 * 1_000_000_000)
            if Task.isCancelled { return }
            guard let self else { return }
            await MainActor.run {
                guard self.pendingConversationListRequestId == requestId else { return }
                self.pendingConversationListRequestId = nil
                self.conversationListState = .error("Failed to load chats. Please try again.")
                self.hasLoadedConversationList = false
            }
        }
    }

    private func cancelConversationListTimeout() {
        conversationListTimeoutTask?.cancel()
        conversationListTimeoutTask = nil
    }

    private func upsertConversation(_ summary: ConversationSummary) {
        if let index = conversations.firstIndex(where: { $0.id == summary.id }) {
            conversations[index] = summary
        } else {
            conversations.append(summary)
        }
        conversations.sort(by: Self.compareConversations)
    }

    private func removeConversation(_ id: UUID) {
        conversations.removeAll(where: { $0.id == id })
    }

    private func markConversationActivity(conversationId: UUID, lastActivityAt: Date) {
        guard let index = conversations.firstIndex(where: { $0.id == conversationId }) else {
            if hasLoadedConversationList {
                reloadConversationList()
            }
            return
        }
        var summary = conversations[index]
        if lastActivityAt > summary.lastActivityAt {
            summary.lastActivityAt = lastActivityAt
            conversations[index] = summary
            conversations.sort(by: Self.compareConversations)
        }
    }

    private func handleConversationDeleted(_ id: UUID) {
        removeConversation(id)
        clearAwaitingResponse(for: id)
        cancelAwaitingTimeout(for: id)

        let contextsToRemove = requestContextsByResponseId
            .filter { $0.value.conversationId == id }
            .map(\.key)
        requestContextsByResponseId = requestContextsByResponseId.filter { $0.value.conversationId != id }
        for responseId in contextsToRemove {
            responseAssistantMessages.removeValue(forKey: responseId)
        }

        responseAssistantMessages = responseAssistantMessages.filter { _, messageId in
            if let message = messages.first(where: { $0.id == messageId }) {
                return message.conversationId != id
            }
            return true
        }

        if currentConversationId == id {
            currentConversationId = nil
            messages = []
            state = .idle
        }
    }

    private static func compareConversations(
        _ lhs: ConversationSummary,
        _ rhs: ConversationSummary
    ) -> Bool {
        if lhs.lastActivityAt != rhs.lastActivityAt {
            return lhs.lastActivityAt > rhs.lastActivityAt
        }
        return lhs.createdAt > rhs.createdAt
    }
}
