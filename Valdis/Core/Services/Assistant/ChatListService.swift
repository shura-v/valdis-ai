//
//  ChatListService.swift
//  Valdis
//
//  Created by ChatGPT on 2025-10-07.
//

import Combine
import Foundation
import Logging

@MainActor
final class ChatListService: ObservableObject {
    // NOTE: Сервис пока напрямую владеет (опциональным) RealtimeAgent. После появления
    // ConversationDirectoryClient он станет зависеть от него, чтобы поддерживать альтернативные
    // транспорты (iCloud, peer-to-peer, оффлайн).
    private let agent: RealtimeAgent?
    private let deps: AppDependencies
    private let historySyncEnabled: Bool
    private let log = Logger(label: "ChatListService")
    private var pendingConversationListRequestId: UUID?
    private var shouldRequestConversationListOnConnect = false
    private var conversationListTimeoutTask: Task<Void, Never>?
    private(set) var hasLoadedConversationList = false

    @Published private(set) var state: State = .idle

    init(agent: RealtimeAgent?, deps: AppDependencies) {
        self.agent = agent
        self.deps = deps
        self.historySyncEnabled = agent?.historySyncEnabled ?? false
        if historySyncEnabled == false {
            hasLoadedConversationList = true
        }
    }

    func loadConversationListIfNeeded() {
        guard historySyncEnabled else {
            hasLoadedConversationList = true
            state = .idle
            return
        }
        guard pendingConversationListRequestId == nil else { return }
        guard hasLoadedConversationList == false else { return }
        requestConversationListOrDefer()
    }

    func reloadConversationList() {
        guard historySyncEnabled else {
            state = .idle
            return
        }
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

        guard historySyncEnabled else {
            Task(priority: .utility) { [weak self, deps, log, conversationId, normalized] in
                do {
                    _ = try await deps.conversations.rename(conversationId, title: normalized)
                } catch {
                    log.error(
                        "Failed to rename conversation",
                        metadata: [
                            "conversationId": .string(conversationId.uuidString),
                            "error": .string(String(describing: error))
                        ]
                    )
                    await MainActor.run {
                        self?.state = .error("Failed to rename conversation.")
                    }
                }
            }
            return
        }

        let event = ConversationRenameRequestEvent(conversation_id: conversationId, title: normalized)
        agent?.send(event: event)
    }

    func deleteConversation(_ conversationId: UUID) {
        guard historySyncEnabled else {
            Task(priority: .utility) { [weak self, deps, log, conversationId] in
                do {
                    _ = try await deps.conversations.delete(conversationId)
                    try await deps.messages.deleteConversation(conversationId)
                } catch {
                    log.error(
                        "Failed to delete conversation",
                        metadata: [
                            "conversationId": .string(conversationId.uuidString),
                            "error": .string(String(describing: error))
                        ]
                    )
                    await MainActor.run {
                        self?.state = .error("Failed to delete conversation.")
                    }
                }
            }
            return
        }

        let event = ConversationDeleteRequestEvent(conversation_id: conversationId)
        agent?.send(event: event)
    }

    func resetForDisconnect() {
        guard historySyncEnabled else {
            state = .idle
            return
        }
        pendingConversationListRequestId = nil
        shouldRequestConversationListOnConnect = false
        hasLoadedConversationList = false
        cancelConversationListTimeout()
        state = .idle
    }

    func handleAgentOpened() {
        guard historySyncEnabled else { return }
        guard agent?.connectionState == .connected else { return }
        if pendingConversationListRequestId == nil,
           (hasLoadedConversationList == false || shouldRequestConversationListOnConnect) {
            requestConversationList()
        }
    }

    func handleConversationListResponse(_ result: ConversationListResponseEvent) {
        guard historySyncEnabled else { return }
        guard result.request_id == pendingConversationListRequestId else { return }
        pendingConversationListRequestId = nil
        hasLoadedConversationList = true
        cancelConversationListTimeout()
        state = .idle
    }

    func handleConversationCreated(_ event: ConversationCreatedEvent) {
        guard historySyncEnabled else { return }
        if event.conversation == nil, hasLoadedConversationList {
            reloadConversationList()
        }
    }

    func handleConversationDeleted(_ id: UUID) {
        guard historySyncEnabled else { return }
        if hasLoadedConversationList == false {
            return
        }
    }

    func handleConversationListError(_ error: ErrorEvent) -> Bool {
        guard historySyncEnabled else { return false }
        guard let requestIdString = error.error.details["request_id"],
              let requestId = UUID(uuidString: requestIdString),
              requestId == pendingConversationListRequestId,
              error.error.details["type"] == RealtimeEventType.conversationListRequest.rawValue else {
            return false
        }
        pendingConversationListRequestId = nil
        cancelConversationListTimeout()
        state = .error(error.error.humanMessage())
        hasLoadedConversationList = false
        return true
    }

    private func requestConversationListOrDefer(forceLoadingState: Bool = false) {
        guard historySyncEnabled else { return }
        guard agent?.connectionState == .connected else {
            shouldRequestConversationListOnConnect = true
            if forceLoadingState || state == .idle {
                state = .loading
            }
            return
        }
        requestConversationList()
    }

    private func requestConversationList() {
        guard historySyncEnabled else { return }
        shouldRequestConversationListOnConnect = false
        state = .loading
        let requestId = UUID()
        pendingConversationListRequestId = requestId
        scheduleConversationListTimeout(for: requestId)
        let event = ConversationListRequestEvent(request_id: requestId)
        agent?.send(event: event)
    }

    private func scheduleConversationListTimeout(for requestId: UUID) {
        guard historySyncEnabled else { return }
        conversationListTimeoutTask?.cancel()
        conversationListTimeoutTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 10 * 1_000_000_000)
            guard let self else { return }
            await MainActor.run {
                guard self.pendingConversationListRequestId == requestId else { return }
                self.pendingConversationListRequestId = nil
                self.state = .error("Failed to load chats. Please try again.")
                self.hasLoadedConversationList = false
            }
        }
    }

    private func cancelConversationListTimeout() {
        conversationListTimeoutTask?.cancel()
        conversationListTimeoutTask = nil
    }
}
