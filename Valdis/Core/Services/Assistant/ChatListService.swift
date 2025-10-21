//
//  ChatListService.swift
//  Valdis
//
//  Created by ChatGPT on 2025-10-07.
//

import Combine
import Foundation

@MainActor
final class ChatListService: ObservableObject {
    // NOTE: Сервис пока напрямую владеет RealtimeAgentProtocol через ChatRealtimeClient. После появления
    // ConversationDirectoryClient он станет зависеть от него, чтобы поддерживать альтернативные транспорты
    // (iCloud, peer-to-peer, оффлайн).
    private let realtime: ChatRealtimeClient
    private let clock: ChatClockClient
    private var pendingConversationListRequestId: UUID?
    private var shouldRequestConversationListOnConnect = false
    private var conversationListTimeoutTask: Task<Void, Never>?
    private(set) var hasLoadedConversationList = false

    @Published private(set) var state: State = .idle

    init(
        realtime: ChatRealtimeClient,
        clock: ChatClockClient
    ) {
        self.realtime = realtime
        self.clock = clock
    }

    convenience init(
        agent: some RealtimeAgentProtocol,
        clock: ChatClockClient = .live(clock: ContinuousClock())
    ) {
        self.init(
            realtime: .live(agent: agent),
            clock: clock
        )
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
        realtime.send(event)
    }

    func deleteConversation(_ conversationId: UUID) {
        let event = ConversationDeleteRequestEvent(conversation_id: conversationId)
        realtime.send(event)
    }

    func resetForDisconnect() {
        pendingConversationListRequestId = nil
        shouldRequestConversationListOnConnect = false
        hasLoadedConversationList = false
        cancelConversationListTimeout()
        state = .idle
    }

    func handleAgentOpened() {
        guard realtime.connectionState() == .connected else { return }
        if pendingConversationListRequestId == nil,
           (hasLoadedConversationList == false || shouldRequestConversationListOnConnect) {
            requestConversationList()
        }
    }

    func handleConversationListResponse(_ result: ConversationListResponseEvent) {
        guard result.request_id == pendingConversationListRequestId else { return }
        pendingConversationListRequestId = nil
        hasLoadedConversationList = true
        cancelConversationListTimeout()
        state = .idle
    }

    func handleConversationCreated(_ event: ConversationCreatedEvent) {
        if event.conversation == nil, hasLoadedConversationList {
            reloadConversationList()
        }
    }

    func handleConversationDeleted(_ id: UUID) {
        if hasLoadedConversationList == false {
            return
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
        state = .error(error.error.humanMessage())
        hasLoadedConversationList = false
        return true
    }

    private func requestConversationListOrDefer(forceLoadingState: Bool = false) {
        guard realtime.connectionState() == .connected else {
            shouldRequestConversationListOnConnect = true
            if forceLoadingState || state == .idle {
                state = .loading
            }
            return
        }
        requestConversationList()
    }

    private func requestConversationList() {
        shouldRequestConversationListOnConnect = false
        state = .loading
        let requestId = UUID()
        pendingConversationListRequestId = requestId
        scheduleConversationListTimeout(for: requestId)
        let event = ConversationListRequestEvent(request_id: requestId)
        realtime.send(event)
    }

    private func scheduleConversationListTimeout(for requestId: UUID) {
        conversationListTimeoutTask?.cancel()
        conversationListTimeoutTask = Task { [weak self] in
            try? await clock.sleep(.seconds(10))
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
