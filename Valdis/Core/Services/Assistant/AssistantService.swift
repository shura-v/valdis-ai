//
//  AssistantService.swift
//  Valdis
//
//  Created by super on 21.09.2025.
//

import SwiftUI
import Combine
import Foundation

@MainActor
final class AssistantService: ObservableObject {
    private let conversationStore: ConversationStore
    private let conversationListStore: ConversationListStore
    private let composerStore: ComposerStore

    var state: State { conversationStore.state }
    var currentConversationId: UUID? { conversationStore.currentConversationId }
    var messages: [MessageSnapshot] { conversationStore.messages }
    var conversationState: ConversationState { conversationStore.conversationState }
    var conversations: [ConversationSummary] { conversationListStore.conversations }
    var conversationListState: ConversationListState { conversationListStore.state }
    var currentConversationTitle: String {
        conversationListStore.title(for: conversationStore.currentConversationId)
    }
    var isResponding: Bool { composerStore.isResponding }
    var isAwaitingResponse: Bool { composerStore.isAwaitingResponse }
    var canCancel: Bool { composerStore.canCancel }

    private let agent: RealtimeAgent

    private enum AwaitingKey: Hashable {
        case existing(UUID)
        case newConversation
    }

    private var awaitingResponseKeys: Set<AwaitingKey> = []
    private var awaitingResponseTimeoutTasks: [AwaitingKey: Task<Void, Never>] = [:]
    private struct PendingHistoryRequest {
        let id: UUID
        let conversationId: UUID
        let fromSeq: Int?
    }

    private var pendingHistoryRequest: PendingHistoryRequest?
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
        agent: RealtimeAgent,
        conversationStore: ConversationStore,
        conversationListStore: ConversationListStore,
        composerStore: ComposerStore
    ) {
        self.agent = agent
        self.conversationStore = conversationStore
        self.conversationListStore = conversationListStore
        self.composerStore = composerStore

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
                self?.conversationStore.setState(.idle)
                self?.responseAssistantMessages.removeAll()
                self?.requestContextsByResponseId.removeAll()
                self?.pendingHistoryRequest = nil
                self?.pendingConversationListRequestId = nil
                self?.conversationListStore.setState(.idle)
                self?.hasLoadedConversationList = false
                self?.cancelConversationListTimeout()
                self?.shouldRequestConversationListOnConnect = false
                self?.refreshComposerState()
            }
        }

        refreshComposerState()
    }

    func loadConversationListIfNeeded() {
        guard pendingConversationListRequestId == nil else { return }
        guard hasLoadedConversationList == false else { return }
        if agent.connectionState != .connected {
            if conversationListStore.state == .idle {
                conversationListStore.setState(.loading)
            }
            shouldRequestConversationListOnConnect = true
            return
        }
        requestConversationList()
    }

    func reloadConversationList() {
        guard pendingConversationListRequestId == nil else { return }
        if agent.connectionState != .connected {
            conversationListStore.setState(.loading)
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
        guard id != conversationStore.currentConversationId else { return }

        clearAllAwaitingResponses()
        conversationStore.clearMessages()
        conversationStore.setCurrentConversationId(id)
        responseAssistantMessages.removeAll()
        requestContextsByResponseId.removeAll()

        if let id {
            conversationStore.setState(.loading)
            conversationStore.setConversationState(.idle, streamingMessageId: nil)
            subscribe(to: id, after: nil)
            requestHistory(for: id)
        } else {
            conversationStore.setState(.idle)
            conversationStore.setConversationState(.idle, streamingMessageId: nil)
            sendSessionUpdate(conversationId: nil, after: nil)
        }

        refreshComposerState()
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
        let conversationId = conversationStore.currentConversationId
        let snapshotConversationId = conversationId ?? .null
        let nextSeq = (conversationStore.messages.map(\.seq).max() ?? 0) + 1
        let assistantSeq = nextSeq + 1

        let userSnapshot = MessageSnapshot(
            id: userMessageId,
            conversationId: snapshotConversationId,
            seq: nextSeq,
            role: .user,
            text: trimmed,
            createdAt: now,
            updatedAt: now
        )
        let assistantSnapshot = MessageSnapshot(
            id: assistantMessageId,
            conversationId: snapshotConversationId,
            seq: assistantSeq,
            role: .assistant,
            text: "",
            createdAt: assistantCreatedAt,
            updatedAt: assistantCreatedAt
        )

        conversationStore.upsert(userSnapshot)
        conversationStore.upsert(assistantSnapshot)
        conversationStore.setConversationState(.streaming, streamingMessageId: assistantMessageId)

        if let conversationId {
            conversationListStore.setState(.sending, for: conversationId)
        }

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

        refreshComposerState()
    }

    func cancel() {
        cancelAwaitingTimeout(for: conversationStore.currentConversationId)

        let assistantId = conversationStore.streamingAssistantMessageId
            ?? currentConversationResponseId().flatMap { responseAssistantMessages[$0] }

        guard let assistantId else {
            if isAwaitingResponse {
                clearAwaitingResponse(for: conversationStore.currentConversationId)
                refreshComposerState()
            }
            return
        }

        let responseId = responseId(forAssistantMessage: assistantId)
            ?? currentConversationResponseId()

        guard let responseId else {
            clearAwaitingResponse(for: conversationStore.currentConversationId)
            refreshComposerState()
            return
        }

        conversationStore.setConversationState(.idle, streamingMessageId: nil)
        if let conversationId = conversationStore.currentConversationId {
            conversationListStore.setState(.idle, for: conversationId)
        }
        removeAssistantMessageIfEmpty(assistantId)
        clearAwaitingResponse(for: conversationStore.currentConversationId)
        agent.send(event: ResponseCancelEvent(response_id: responseId))

        responseAssistantMessages.removeValue(forKey: responseId)
        requestContextsByResponseId.removeValue(forKey: responseId)
        refreshComposerState()
    }

    func retry(assistantMessageId: UUID) {
        guard !isResponding else { return }
        guard let responseId = responseId(forAssistantMessage: assistantMessageId),
              var context = requestContextsByResponseId[responseId] else { return }

        let conversationId = context.conversationId ?? conversationStore.currentConversationId
        guard let conversationId, conversationId == conversationStore.currentConversationId else { return }

        context.conversationId = conversationId
        requestContextsByResponseId[responseId] = context

        let now = Date()
        conversationStore.updateAssistantMessageText(id: assistantMessageId, text: "")
        conversationStore.setConversationState(.streaming, streamingMessageId: assistantMessageId)
        conversationListStore.setState(.sending, for: conversationId)
        if let index = conversationStore.messages.firstIndex(where: { $0.id == context.userMessageId }) {
            let original = conversationStore.messages[index]
            conversationStore.upsert(
                MessageSnapshot(
                    id: original.id,
                    conversationId: original.conversationId,
                    seq: original.seq,
                    role: original.role,
                    text: original.text,
                    createdAt: original.createdAt,
                    updatedAt: now
                )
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

        refreshComposerState()
    }

    private func requestHistory(for conversationId: UUID, since seq: Int? = nil) {
        let requestId = UUID()
        pendingHistoryRequest = PendingHistoryRequest(
            id: requestId,
            conversationId: conversationId,
            fromSeq: seq
        )
        let event = ConversationHistoryRequestEvent(
            request_id: requestId,
            conversation_id: conversationId,
            since_seq: seq
        )
        agent.send(event: event)
    }

    private func requestConversationList() {
        shouldRequestConversationListOnConnect = false
        conversationListStore.setState(.loading)
        let requestId = UUID()
        pendingConversationListRequestId = requestId
        scheduleConversationListTimeout(for: requestId)
        let event = ConversationsListRequestEvent(request_id: requestId)
        agent.send(event: event)
    }

    private func handleAgentOpened() {
        guard agent.connectionState == .connected else { return }

        if pendingConversationListRequestId == nil {
            if hasLoadedConversationList == false || shouldRequestConversationListOnConnect {
                requestConversationList()
            }
        }

        if let conversationId = conversationStore.currentConversationId {
            let lastSeq = conversationStore.messages.map(\.seq).max()
            subscribe(to: conversationId, after: lastSeq)
            if pendingHistoryRequest == nil {
                requestHistory(for: conversationId, since: lastSeq)
            }
        }
    }

    private func subscribe(to conversationId: UUID, after seq: Int?) {
        sendSessionUpdate(conversationId: conversationId, after: seq)
    }

    private func sendSessionUpdate(conversationId: UUID?, after: Int?) {
        let event = SessionUpdateEvent(
            conversation_id: conversationId,
            after_seq: after
        )
        agent.send(event: event)
    }

    private func handle(event: RealtimeEvent) {
        switch type(of: event).eventType {
        case .conversationCreated:
            guard let created = event as? ConversationCreatedEvent else { return }
            if let dto = created.conversation {
                conversationListStore.upsert(ConversationSummary(dto: dto))
            } else if hasLoadedConversationList {
                reloadConversationList()
            }
            conversationStore.setCurrentConversationId(created.conversation_id)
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
            conversationStore.setState(.loading)
            subscribe(to: created.conversation_id, after: nil)
            requestHistory(for: created.conversation_id)
            refreshComposerState()
        case .conversationUpdated:
            guard let updated = event as? ConversationUpdatedEvent else { return }
            conversationListStore.upsert(ConversationSummary(dto: updated.conversation))
            if updated.conversation_id == conversationStore.currentConversationId {
                let streamingId = updated.conversation.state == .streaming ? conversationStore.streamingAssistantMessageId : nil
                conversationStore.setConversationState(updated.conversation.state, streamingMessageId: streamingId)
            }
        case .conversationHistoryResult:
            guard let result = event as? ConversationHistoryResultEvent else { return }
            guard let pending = pendingHistoryRequest, result.request_id == pending.id else { return }
            pendingHistoryRequest = nil
            guard result.conversation_id == conversationStore.currentConversationId else { return }
            let snapshots = result.messages
                .map { $0.toSnapshot() }
                .sorted(by: ConversationStore.compareMessages)
            if pending.fromSeq == nil {
                conversationStore.replaceMessages(snapshots)
            } else {
                for message in snapshots {
                    conversationStore.upsert(message)
                }
            }
            if let lastSeq = conversationStore.messages.map(\.seq).max() {
                subscribe(to: result.conversation_id, after: lastSeq)
            }
            conversationStore.setState(.idle)
            conversationStore.setConversationState(.idle, streamingMessageId: nil)
            refreshComposerState()
        case .messageCreated:
            guard let created = event as? MessageCreatedEvent else { return }
            let didUpdateList = conversationListStore.markActivity(
                conversationId: created.conversation_id,
                lastActivityAt: created.message.updated_at
            )
            if didUpdateList == false, hasLoadedConversationList {
                reloadConversationList()
            }
            guard created.conversation_id == conversationStore.currentConversationId else { return }
            conversationStore.upsert(created.message.toSnapshot())
            refreshComposerState()
        case .messageUpdated:
            guard let updated = event as? MessageUpdatedEvent else { return }
            let didUpdateList = conversationListStore.markActivity(
                conversationId: updated.conversation_id,
                lastActivityAt: updated.message.updated_at
            )
            if didUpdateList == false, hasLoadedConversationList {
                reloadConversationList()
            }
            guard updated.conversation_id == conversationStore.currentConversationId else { return }
            let message = updated.message.toSnapshot()
            conversationStore.upsert(message)
            refreshComposerState()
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
            conversationListStore.setState(.streaming, for: started.conversation_id)
            if conversationMatchesCurrent(started.conversation_id) {
                conversationStore.setConversationState(.streaming, streamingMessageId: started.assistant_message_id)
                clearAwaitingResponse(for: started.conversation_id)
                cancelAwaitingTimeout(for: started.conversation_id)
            }
            refreshComposerState()
        case .responseOutputText:
            guard let output = event as? ResponseOutputTextEvent else { return }
            guard responseBelongsToCurrentConversation(output.response_id) else { return }
            guard let messageId = responseAssistantMessages[output.response_id] else { return }
            conversationStore.updateAssistantMessageText(id: messageId, text: output.text)
        case .responseCompleted:
            guard let completed = event as? ResponseCompletedEvent else { return }
            let conversationId = conversationId(for: completed.response_id)
            clearRequestContext(forResponseId: completed.response_id)
            if let conversationId {
                conversationListStore.setState(.idle, for: conversationId)
            }
            if conversationMatchesCurrent(conversationId) {
                conversationStore.setConversationState(.idle, streamingMessageId: nil)
                clearAwaitingResponse(for: conversationId)
                cancelAwaitingTimeout(for: conversationId)
            }
            refreshComposerState()
        case .responseCancelled:
            guard let cancelled = event as? ResponseCancelledEvent else { return }
            let conversationId = conversationId(for: cancelled.response_id)
            clearRequestContext(forResponseId: cancelled.response_id)
            if let messageId = responseAssistantMessages.removeValue(forKey: cancelled.response_id),
               conversationMatchesCurrent(conversationId) {
                removeAssistantMessageIfEmpty(messageId)
            } else {
                _ = responseAssistantMessages.removeValue(forKey: cancelled.response_id)
            }
            if let conversationId {
                conversationListStore.setState(.idle, for: conversationId)
            }
            if conversationMatchesCurrent(conversationId) {
                conversationStore.setConversationState(.idle, streamingMessageId: nil)
                clearAwaitingResponse(for: conversationId)
                cancelAwaitingTimeout(for: conversationId)
            }
            refreshComposerState()
        case .responseError:
            guard let error = event as? ResponseErrorEvent else { return }
            let conversationId = conversationId(for: error.response_id)
            let humanMessage = error.error.humanMessage()
            if let conversationId {
                conversationListStore.setState(.error(humanMessage), for: conversationId)
            }
            if let messageId = responseAssistantMessages.removeValue(forKey: error.response_id),
               conversationMatchesCurrent(conversationId) {
                removeAssistantMessageIfEmpty(messageId)
            }
            if let conversationId, var context = requestContextsByResponseId[error.response_id] {
                context.conversationId = conversationId
                requestContextsByResponseId[error.response_id] = context
            }
            if conversationMatchesCurrent(conversationId) {
                conversationStore.setConversationState(.error(humanMessage), streamingMessageId: nil)
                clearAwaitingResponse(for: conversationId)
                cancelAwaitingTimeout(for: conversationId)
            }
            refreshComposerState()
        case .error:
            guard let err = event as? ErrorEvent else { return }
            if let requestIdString = err.error.details["request_id"],
               let requestId = UUID(uuidString: requestIdString),
               requestId == pendingConversationListRequestId,
               err.error.details["type"] == RealtimeEventType.conversationsListRequest.rawValue {
                pendingConversationListRequestId = nil
                cancelConversationListTimeout()
                conversationListStore.setState(.error(err.error.humanMessage()))
                hasLoadedConversationList = false
                return
            }
            if let requestIdString = err.error.details["request_id"],
               let requestId = UUID(uuidString: requestIdString),
               let pending = pendingHistoryRequest,
               requestId == pending.id,
               err.error.details["type"] == RealtimeEventType.conversationHistoryRequest.rawValue {
                pendingHistoryRequest = nil
                if pending.conversationId == conversationStore.currentConversationId,
                   conversationStore.state == .loading {
                    clearAllAwaitingResponses()
                    conversationStore.setState(.error(err.error.humanMessage()))
                    refreshComposerState()
                }
                return
            }
            if conversationStore.state == .loading {
                clearAllAwaitingResponses()
                conversationStore.setState(.error(err.error.humanMessage()))
                refreshComposerState()
            }
        case .conversationsListResult:
            guard let result = event as? ConversationsListResultEvent else { return }
            guard result.request_id == pendingConversationListRequestId else { return }
            pendingConversationListRequestId = nil
            hasLoadedConversationList = true
            let summaries = result.conversations.map { ConversationSummary(dto: $0) }
            conversationListStore.replace(summaries)
            cancelConversationListTimeout()
            conversationListStore.setState(.idle)
        default:
            break
        }
    }

    private func clearRequestContext(forResponseId responseId: String) {
        _ = requestContextsByResponseId.removeValue(forKey: responseId)
    }

    private func responseId(forAssistantMessage messageId: UUID) -> String? {
        responseAssistantMessages.first { $0.value == messageId }?.key
    }

    private func removeAssistantMessageIfEmpty(_ messageId: UUID) {
        if let message = conversationStore.messages.first(where: { $0.id == messageId }),
           message.text.isEmpty {
            conversationStore.removeMessage(id: messageId)
        }
    }

    private func markAwaitingResponse(for conversationId: UUID?) {
        awaitingResponseKeys.insert(awaitingKey(for: conversationId))
        refreshComposerState()
    }

    private func clearAwaitingResponse(for conversationId: UUID?) {
        awaitingResponseKeys.remove(awaitingKey(for: conversationId))
        refreshComposerState()
    }

    private func clearAllAwaitingResponses() {
        awaitingResponseKeys.removeAll()
        cancelAllAwaitingTimeouts()
        refreshComposerState()
    }

    private func awaitingKey(for conversationId: UUID?) -> AwaitingKey {
        if let conversationId, conversationId != .null {
            return .existing(conversationId)
        }
        return .newConversation
    }

    private func conversationMatchesCurrent(_ conversationId: UUID?) -> Bool {
        if let conversationId {
            if let currentConversationId = conversationStore.currentConversationId {
                return conversationId == currentConversationId
            }
            return awaitingResponseKeys.contains(.newConversation)
        }
        return conversationStore.currentConversationId == nil
    }

    private func conversationId(for responseId: String) -> UUID? {
        if let context = requestContextsByResponseId[responseId] {
            return context.conversationId
        }
        if let messageId = responseAssistantMessages[responseId],
           let message = conversationStore.messages.first(where: { $0.id == messageId }),
           message.conversationId != .null {
            return message.conversationId
        }
        return nil
    }

    private func responseBelongsToCurrentConversation(_ responseId: String) -> Bool {
        if let currentConversationId = conversationStore.currentConversationId {
            if let context = requestContextsByResponseId[responseId],
               context.conversationId == currentConversationId {
                return true
            }
            if let messageId = responseAssistantMessages[responseId],
               let message = conversationStore.messages.first(where: { $0.id == messageId }) {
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
               let message = conversationStore.messages.first(where: { $0.id == messageId }) {
                return message.conversationId == .null
            }
            return false
        }
    }

    private func currentConversationResponseId() -> String? {
        if let conversationId = conversationStore.currentConversationId {
            for (responseId, messageId) in responseAssistantMessages {
                if let message = conversationStore.messages.first(where: { $0.id == messageId }) {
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
                if let message = conversationStore.messages.first(where: { $0.id == messageId }),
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
                   let assistantId = self.conversationStore.streamingAssistantMessageId {
                    let message = "Request timed out"
                    self.removeAssistantMessageIfEmpty(assistantId)
                    self.conversationStore.setConversationState(.error(message), streamingMessageId: nil)
                    if let conversationId {
                        self.conversationListStore.setState(.error(message), for: conversationId)
                    }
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

    private func handleConversationDeleted(_ id: UUID) {
        conversationListStore.remove(id)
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
            if let message = conversationStore.messages.first(where: { $0.id == messageId }) {
                return message.conversationId != id
            }
            return true
        }

        if conversationStore.currentConversationId == id {
            conversationStore.setCurrentConversationId(nil)
            conversationStore.clearMessages()
            conversationStore.setState(.idle)
            conversationStore.setConversationState(.idle, streamingMessageId: nil)
        }

        refreshComposerState()
    }

    private func refreshComposerState() {
        let awaiting = awaitingResponseKeys.contains(awaitingKey(for: conversationStore.currentConversationId))
        let streaming = conversationStore.conversationState == .streaming
        let hasResponse = currentConversationResponseId() != nil
        composerStore.update(
            isAwaitingResponse: awaiting,
            isStreaming: streaming,
            hasInFlightResponse: hasResponse
        )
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
                self.conversationListStore.setState(.error("Failed to load chats. Please try again."))
                self.hasLoadedConversationList = false
            }
        }
    }

    private func cancelConversationListTimeout() {
        conversationListTimeoutTask?.cancel()
        conversationListTimeoutTask = nil
    }
}
