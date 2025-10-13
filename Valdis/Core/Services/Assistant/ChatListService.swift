//
//  ChatListService.swift
//  Valdis
//
//  Created by ChatGPT on 2025-10-07.
//

import Foundation

@MainActor
final class ChatListService: ObservableObject {
    private let agent: RealtimeAgent
    private let conversationListStore: ConversationListStore
    private var pendingConversationListRequestId: UUID?
    private var shouldRequestConversationListOnConnect = false
    private var conversationListTimeoutTask: Task<Void, Never>?
    private(set) var hasLoadedConversationList = false

    init(agent: RealtimeAgent, conversationListStore: ConversationListStore) {
        self.agent = agent
        self.conversationListStore = conversationListStore
    }

    @MainActor
    deinit {
        cancelConversationListTimeout()
    }

    var state: State { conversationListStore.state }

    var conversations: [ConversationSummary] { conversationListStore.conversations }

    func title(for conversationId: UUID?) -> String {
        conversationListStore.title(for: conversationId)
    }

    func loadConversationListIfNeeded() {
        guard pendingConversationListRequestId == nil else { return }
        guard hasLoadedConversationList == false else { return }
        requestConversationListOrDefer()
    }

    func reloadConversationList() {
        guard pendingConversationListRequestId == nil else { return }
        hasLoadedConversationList = false
        requestConversationListOrDefer(forceLoadingState: true)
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

    func resetForDisconnect() {
        pendingConversationListRequestId = nil
        shouldRequestConversationListOnConnect = false
        hasLoadedConversationList = false
        cancelConversationListTimeout()
        conversationListStore.setState(.idle)
    }

    func handleAgentOpened() {
        guard agent.connectionState == .connected else { return }
        if pendingConversationListRequestId == nil,
           (hasLoadedConversationList == false || shouldRequestConversationListOnConnect) {
            requestConversationList()
        }
    }

    func setState(_ state: ConversationSummary.UIState, for conversationId: UUID) {
        conversationListStore.setState(state, for: conversationId)
    }

    @discardableResult
    func markActivity(conversationId: UUID, lastActivityAt: Date) -> Bool {
        conversationListStore.markActivity(conversationId: conversationId, lastActivityAt: lastActivityAt)
    }

    func removeConversation(_ id: UUID) {
        conversationListStore.remove(id)
    }

    func upsertConversation(_ summary: ConversationSummary) {
        conversationListStore.upsert(summary)
    }

    func replaceConversations(_ summaries: [ConversationSummary]) {
        conversationListStore.replace(summaries)
        hasLoadedConversationList = true
    }

    func handleConversationListResponse(_ result: ConversationListResponseEvent) {
        guard result.request_id == pendingConversationListRequestId else { return }
        pendingConversationListRequestId = nil
        hasLoadedConversationList = true
        cancelConversationListTimeout()
        let summaries = result.conversations.map { ConversationSummary(dto: $0) }
        conversationListStore.replace(summaries)
        conversationListStore.setState(.idle)
    }

    func handleConversationCreated(_ event: ConversationCreatedEvent) {
        if let dto = event.conversation {
            upsertConversation(ConversationSummary(dto: dto))
        } else if hasLoadedConversationList {
            reloadConversationList()
        }
    }

    func handleConversationUpdated(_ event: ConversationUpdatedEvent) {
        upsertConversation(ConversationSummary(dto: event.conversation))
    }

    func handleConversationDeleted(_ id: UUID) {
        removeConversation(id)
    }

    func handleConversationMessageCreated(_ event: ConversationMessageCreatedEvent) {
        let didUpdate = markActivity(
            conversationId: event.conversation_id,
            lastActivityAt: event.message.updated_at
        )
        if didUpdate == false, hasLoadedConversationList {
            reloadConversationList()
        }
    }

    func handleConversationMessageUpdated(_ event: ConversationMessageUpdatedEvent) {
        let didUpdate = markActivity(
            conversationId: event.conversation_id,
            lastActivityAt: event.message.updated_at
        )
        if didUpdate == false, hasLoadedConversationList {
            reloadConversationList()
        }
    }

    func handleConversationListError(_ error: ErrorEvent) -> Bool {
        guard let requestIdString = error.error.details["request_id"],
              let requestId = UUID(uuidString: requestIdString),
              requestId == pendingConversationListRequestId,
              error.error.details["type"] == RealtimeEventType.conversationListRequest.rawValue else {
            return false
        }
        pendingConversationListRequestId = nil
        cancelConversationListTimeout()
        conversationListStore.setState(.error(error.error.humanMessage()))
        hasLoadedConversationList = false
        return true
    }

    private func requestConversationListOrDefer(forceLoadingState: Bool = false) {
        guard agent.connectionState == .connected else {
            shouldRequestConversationListOnConnect = true
            if forceLoadingState || conversationListStore.state == .idle {
                conversationListStore.setState(.loading)
            }
            return
        }
        requestConversationList()
    }

    private func requestConversationList() {
        shouldRequestConversationListOnConnect = false
        conversationListStore.setState(.loading)
        let requestId = UUID()
        pendingConversationListRequestId = requestId
        scheduleConversationListTimeout(for: requestId)
        let event = ConversationListRequestEvent(request_id: requestId)
        agent.send(event: event)
    }

    private func scheduleConversationListTimeout(for requestId: UUID) {
        conversationListTimeoutTask?.cancel()
        conversationListTimeoutTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 10 * 1_000_000_000)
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
