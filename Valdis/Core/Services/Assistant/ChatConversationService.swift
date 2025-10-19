//
//  ChatConversationService.swift
//  Valdis
//
//  Created by super on 21.09.2025.
//

import Combine
import Foundation
import Logging
import SwiftUI

@MainActor
final class ChatConversationService: ObservableObject {
    private struct PendingHistoryRequest {
        let id: UUID
        let conversationId: UUID
        let fromSeq: Int?
    }

    private struct BufferedMessage {
        let conversationId: UUID
        let payload: ProviderResponseCreateEvent.Message
        let order: Int
    }

    @Published private(set) var state: State = .idle
    @Published private(set) var currentConversationId: UUID? {
        didSet {
            if settings.activeConversationId != currentConversationId {
                settings.activeConversationId = currentConversationId
            }
        }
    }

    private let agent: RealtimeAgent?
    private let deps: AppDependencies
    private let chatListService: ChatListService
    private let selection: SelectionContext
    private let settings: AppSettings
    private let log: Logger
    private let workflowManager: InferenceWorkflowManaging
    private let historySyncEnabled: Bool

    private var conversationRepo: ConversationRepo { deps.conversations }
    private var messageRepo: MessageRepo { deps.messages }

    private var hasRequestedPrimarySync = false
    private var pendingHistoryRequest: PendingHistoryRequest?
    private var outgoingMessageBuffer: [UUID: BufferedMessage] = [:]
    private var outgoingMessageBufferSequence = 0
    private var shouldFlushBufferAfterHistory = false
    private var awaitingConversationCreation: Set<UUID> = []

    init(
        agent: RealtimeAgent?,
        deps: AppDependencies,
        chatListService: ChatListService,
        selection: SelectionContext,
        workflowManager: InferenceWorkflowManaging
    ) {
        self.agent = agent
        self.deps = deps
        self.chatListService = chatListService
        self.selection = selection
        self.settings = deps.settings
        self.log = Logger(label: "ChatConversationService")
        self.currentConversationId = settings.activeConversationId
        self.workflowManager = workflowManager
        self.historySyncEnabled = agent?.historySyncEnabled ?? false
    }

    func setConversationId(_ id: UUID?) {
        log.info("Switching from \(currentConversationId?.uuidString ?? "none") to conversation: \(id?.uuidString ?? "new")")

        guard id != currentConversationId else { return }
        currentConversationId = id
        pendingHistoryRequest = nil
        shouldFlushBufferAfterHistory = false

        guard historySyncEnabled else {
            state = .idle
            return
        }

        if let id {
            state = .loading
            subscribe(to: id, after: nil)
            requestHistory(for: id)
        } else {
            state = .idle
            sendConversationSubscribe(conversationId: nil, after: nil)
        }
    }

    func sendText(_ text: String) {
        Task { [weak self] in
            await self?.sendTextSequentially(text)
        }
    }

    @MainActor
    private func sendTextSequentially(_ text: String) async {
        await validatePersistedActiveConversation()

        let normalized = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard normalized.isEmpty == false else { return }

        let now = Date()
        let messageId = UUID()
        var targetConversationId = currentConversationId

        if targetConversationId == nil {
            let newConversationId = UUID()
            do {
                try await conversationRepo.create(
                    id: newConversationId,
                    title: nil,
                    createdAt: now,
                    state: .sending
                )
                currentConversationId = newConversationId
                targetConversationId = newConversationId
            } catch {
                log.error("Failed to create conversation \(newConversationId): \(String(describing: error))")
                return
            }
            if historySyncEnabled {
                awaitingConversationCreation.insert(newConversationId)
                sendConversationCreate(conversationId: newConversationId)
            }
        }

        guard let conversationId = targetConversationId else { return }

        let payload = ProviderResponseCreateEvent.Message(text: normalized, id: messageId)
        let snapshot = MessageSnapshot(
            id: messageId,
            conversationId: conversationId,
            seq: 0,
            role: .user,
            text: normalized,
            createdAt: now,
            updatedAt: now
        )

        do {
            try await messageRepo.upsert(snapshot)
        } catch {
            log.error("Failed to persist user message \(snapshot.id): \(String(describing: error))")
        }

        markActivity(conversationId: conversationId, at: now)
        updateConversationState(conversationId: conversationId, state: .sending)

        storeBufferedMessage(payload, conversationId: conversationId)
        flushBufferedMessages()
    }

    func retryActiveInference() {
        Task { [weak self] in
            guard let self else { return }

            let requiresConnection = await self.workflowManager.requiresConnection()
            let isConnected = await MainActor.run { self.agent?.connectionState == .connected }

            if requiresConnection && isConnected == false {
                return
            }

            guard let conversationId = self.currentConversationId else { return }

            await MainActor.run {
                self.updateConversationState(conversationId: conversationId, state: .sending)
                self.flushBufferedMessages(forcingConversations: [conversationId])
            }
        }
    }

    func requestHistoryForCurrentConversation(shouldFlush: Bool) {
        guard historySyncEnabled else {
            if shouldFlush {
                flushBufferedMessages()
            }
            return
        }
        guard agent?.connectionState == .connected else {
            if shouldFlush {
                flushBufferedMessages()
            }
            return
        }
        guard let conversationId = currentConversationId else {
            if shouldFlush {
                flushBufferedMessages()
            }
            return
        }
        shouldFlushBufferAfterHistory = shouldFlush
        Task { [weak self] in
            guard let self else { return }
            let lastAcked = await self.lastAcknowledgedSequence(for: conversationId)
            await MainActor.run {
                self.subscribe(to: conversationId, after: lastAcked)
                if let pending = self.pendingHistoryRequest,
                   pending.conversationId == conversationId,
                   pending.fromSeq == lastAcked {
                    return
                }
                self.requestHistory(for: conversationId, since: lastAcked)
            }
        }
    }

    private func requestHistory(for conversationId: UUID, since seq: Int? = nil) {
        guard historySyncEnabled else { return }
        let requestId = UUID()
        pendingHistoryRequest = PendingHistoryRequest(id: requestId, conversationId: conversationId, fromSeq: seq)
        let event = ConversationHistoryRequestEvent(
            request_id: requestId,
            conversation_id: conversationId,
            since_seq: seq
        )
        agent?.send(event: event)
    }

    private func storeBufferedMessage(_ message: ProviderResponseCreateEvent.Message, conversationId: UUID) {
        outgoingMessageBufferSequence += 1
        outgoingMessageBuffer[message.id] = BufferedMessage(
            conversationId: conversationId,
            payload: message,
            order: outgoingMessageBufferSequence
        )
    }

    private func sendConversationCreate(conversationId: UUID) {
        guard historySyncEnabled else { return }
        guard agent?.connectionState == .connected else { return }
        let event = ConversationCreateEvent(conversation_id: conversationId)
        agent?.send(event: event)
    }

    private func flushBufferedMessages(forcingConversations forcedConversationIds: [UUID] = []) {
        Task { [weak self] in
            guard let self else { return }

            let requiresConnection = await self.workflowManager.requiresConnection()
            let isConnected = await MainActor.run { self.agent?.connectionState == .connected }

            if requiresConnection && isConnected == false {
                return
            }

            let events: [ProviderResponseCreateEvent] = await MainActor.run { [self] in
                var grouped = Dictionary(grouping: self.outgoingMessageBuffer.values, by: { $0.conversationId })
                for conversationId in forcedConversationIds where grouped[conversationId] == nil {
                    grouped[conversationId] = []
                }

                var pendingEvents: [ProviderResponseCreateEvent] = []
                let snapshot = self.selection.llm
                let model = snapshot?.resourceID ?? ""
                let params = snapshot?.params

                for (conversationId, bufferedMessages) in grouped {
                    if self.awaitingConversationCreation.contains(conversationId) {
                        continue
                    }

                    let messages = bufferedMessages
                        .sorted(by: { $0.order < $1.order })
                        .map(\.payload)

                    self.updateConversationState(conversationId: conversationId, state: .sending)

                    let event = ProviderResponseCreateEvent(
                        conversation_id: conversationId,
                        messages: messages,
                        model: model,
                        params: params
                    )
                    pendingEvents.append(event)
                }

                return pendingEvents
            }

            for event in events {
                await self.workflowManager.submit(event: event)
            }
        }
    }

    private func removeBufferedMessage(id: UUID) {
        guard outgoingMessageBuffer.removeValue(forKey: id) != nil else { return }
        flushBufferedMessages()
    }

    private func discardBufferedMessages(withIDs ids: some Sequence<UUID>) {
        for id in ids {
            outgoingMessageBuffer.removeValue(forKey: id)
        }
    }

    private func lastAcknowledgedSequence(for conversationId: UUID) async -> Int? {
        let pendingIds = Set(
            outgoingMessageBuffer
                .values
                .filter { $0.conversationId == conversationId }
                .map { $0.payload.id }
        )
        do {
            return try await messageRepo.highestAcknowledgedSequence(
                conversationId: conversationId,
                excluding: pendingIds
            )
        } catch {
            log.error("Failed to fetch highest acknowledged sequence for \(conversationId): \(String(describing: error))")
            return nil
        }
    }

    func handleAgentOpened() {
        guard agent?.connectionState == .connected else { return }
        if historySyncEnabled {
            for conversationId in awaitingConversationCreation {
                sendConversationCreate(conversationId: conversationId)
            }
            startPrimarySyncIfNeeded()
            requestHistoryForCurrentConversation(shouldFlush: true)
        }
        flushBufferedMessages()
    }

    func handleAgentClosed() {
        state = .idle
        pendingHistoryRequest = nil
        shouldFlushBufferAfterHistory = false
        if historySyncEnabled {
            chatListService.resetForDisconnect()
        }
        hasRequestedPrimarySync = false
    }

    private func subscribe(to conversationId: UUID, after seq: Int?) {
        guard historySyncEnabled else { return }
        sendConversationSubscribe(conversationId: conversationId, after: seq)
    }

    private func sendConversationSubscribe(conversationId: UUID?, after: Int?) {
        guard historySyncEnabled else { return }
        let event = ConversationSubscribeEvent(
            conversation_id: conversationId,
            after_seq: after
        )
        agent?.send(event: event)
    }

    func handleAgentEvent(_ event: RealtimeEvent) {
        guard historySyncEnabled else { return }
        switch type(of: event).eventType {
        case .conversationCreated:
            guard let created = event as? ConversationCreatedEvent else { return }
            chatListService.handleConversationCreated(created)
            allowPersistence(for: [created.conversation_id])
            if let dto = created.conversation {
                persistConversations([dto])
            }
            awaitingConversationCreation.remove(created.conversation_id)
            if currentConversationId == created.conversation_id {
                let hasBufferedMessages = outgoingMessageBuffer
                    .values
                    .contains(where: { $0.conversationId == created.conversation_id })
                if hasBufferedMessages {
                    state = .idle
                } else {
                    state = .loading
                    requestHistory(for: created.conversation_id)
                }
                subscribe(to: created.conversation_id, after: nil)
            } else if currentConversationId == nil {
                currentConversationId = created.conversation_id
                state = .idle
                subscribe(to: created.conversation_id, after: nil)
                requestHistory(for: created.conversation_id)
            }
            flushBufferedMessages()
        case .conversationUpdated:
            guard let updated = event as? ConversationUpdatedEvent else { return }
            allowPersistence(for: [updated.conversation.id])
            persistConversations([updated.conversation])
        case .conversationHistoryResponse:
            guard let result = event as? ConversationHistoryResponseEvent else { return }
            guard let pending = pendingHistoryRequest, result.request_id == pending.id else { return }
            pendingHistoryRequest = nil
            guard result.conversation_id == currentConversationId else { return }
            persistMessages(result.messages)
            let deliveredIDs = result.messages
                .map(\.id)
                .filter { outgoingMessageBuffer[$0] != nil }
            if deliveredIDs.isEmpty == false {
                discardBufferedMessages(withIDs: deliveredIDs)
            }
            if shouldFlushBufferAfterHistory {
                shouldFlushBufferAfterHistory = false
                flushBufferedMessages()
            }
            state = .idle
        case .conversationMessageCreated:
            guard let created = event as? ConversationMessageCreatedEvent else { return }
            removeBufferedMessage(id: created.message.id)
            persistMessages([created.message])
            markActivity(conversationId: created.conversation_id, at: created.message.updated_at)
        case .conversationMessageUpdated:
            guard let updated = event as? ConversationMessageUpdatedEvent else { return }
            persistMessages([updated.message])
            markActivity(conversationId: updated.conversation_id, at: updated.message.updated_at)
        case .conversationMessageIgnored:
            guard let ignored = event as? ConversationMessageIgnoredEvent else { return }
            removeBufferedMessage(id: ignored.message_id)
        case .conversationDeleted:
            guard let deleted = event as? ConversationDeletedEvent else { return }
            chatListService.handleConversationDeleted(deleted.conversation_id)
            handleConversationDeleted(deleted.conversation_id)
            deleteConversationData(deleted.conversation_id)
        case .conversationListResponse:
            guard let result = event as? ConversationListResponseEvent else { return }
            chatListService.handleConversationListResponse(result)
            allowPersistence(for: result.conversations.map(\.id))
            persistConversations(result.conversations)
        case .error:
            guard let err = event as? ErrorEvent else { return }
            if chatListService.handleConversationListError(err) {
                return
            }
            if let requestIdString = err.error.details["request_id"],
               let requestId = UUID(uuidString: requestIdString),
               let pending = pendingHistoryRequest,
               requestId == pending.id,
               err.error.details["type"] == RealtimeEventType.conversationHistoryRequest.rawValue {
                pendingHistoryRequest = nil
                if pending.conversationId == currentConversationId, state == .loading {
                    state = .error(err.error.humanMessage())
                }
                if shouldFlushBufferAfterHistory {
                    shouldFlushBufferAfterHistory = false
                    flushBufferedMessages()
                }
                return
            }
            if let type = err.error.details["type"],
               type == RealtimeEventType.conversationCreate.rawValue,
               let conversationIdString = err.error.details["conversation_id"],
               let conversationId = UUID(uuidString: conversationIdString) {
                awaitingConversationCreation.remove(conversationId)
                outgoingMessageBuffer = outgoingMessageBuffer.filter { $0.value.conversationId != conversationId }
                updateConversationState(conversationId: conversationId, state: .error(err.error.humanMessage()))
                if currentConversationId == conversationId {
                    state = .error(err.error.humanMessage())
                }
                return
            }
            if state == .loading {
                state = .error(err.error.humanMessage())
            }
        default:
            break
        }
    }

    private func handleConversationDeleted(_ id: UUID) {
        awaitingConversationCreation.remove(id)
        outgoingMessageBuffer = outgoingMessageBuffer.filter { $0.value.conversationId != id }
        if currentConversationId == id {
            currentConversationId = nil
            state = .idle
        }
    }

    @MainActor
    private func validatePersistedActiveConversation() async {
        guard let conversationId = currentConversationId else { return }

        do {
            if let isDeleted = try await conversationRepo.deletionState(for: conversationId) {
                if isDeleted {
                    log.warning(
                        "Active conversation was deleted; clearing selection",
                        metadata: ["conversationId": .string(conversationId.uuidString)]
                    )
                    awaitingConversationCreation.remove(conversationId)
                    outgoingMessageBuffer = outgoingMessageBuffer.filter { $0.value.conversationId != conversationId }
                    if currentConversationId == conversationId {
                        currentConversationId = nil
                        state = .idle
                    }
                }
            } else {
                log.warning(
                    "Active conversation missing from persistence.",
                    metadata: ["conversationId": .string(conversationId.uuidString)]
                )
                setConversationId(nil)
            }
        } catch {
            log.error(
                "Failed to validate active conversation",
                metadata: [
                    "conversationId": .string(conversationId.uuidString),
                    "error": .string(String(describing: error))
                ]
            )
        }
    }

    private func startPrimarySyncIfNeeded() {
        guard historySyncEnabled else { return }
        guard hasRequestedPrimarySync == false else { return }
        hasRequestedPrimarySync = true
        chatListService.loadConversationListIfNeeded()
    }

    private func persistConversations(_ dtos: [ConversationDTO]) {
        guard dtos.isEmpty == false else { return }
        Task(priority: .utility) { [deps, log, dtos] in
            let conversationRepo = deps.conversations
            do {
                try await conversationRepo.importConversations(dtos)
            } catch {
                log.error("Failed to import conversations: \(String(describing: error))")
            }
        }
    }

    private func persistMessages(_ dtos: [MessageDTO]) {
        guard dtos.isEmpty == false else { return }
        Task(priority: .utility) { [deps, log, dtos] in
            let messageRepo = deps.messages
            do {
                try await messageRepo.importMessages(dtos)
            } catch {
                log.error("Failed to import messages: \(String(describing: error))")
            }
        }
    }

    private func deleteConversationData(_ id: UUID) {
        Task(priority: .utility) { [deps, log, id] in
            let conversationRepo = deps.conversations
            do {
                _ = try await conversationRepo.delete(id)
            } catch {
                log.error("Failed to soft-delete conversation \(id): \(String(describing: error))")
            }
        }
    }

    private func allowPersistence(for ids: [UUID]) {
        guard ids.isEmpty == false else { return }
        Task(priority: .utility) { [deps, log, ids] in
            let conversationRepo = deps.conversations
            do {
                try await conversationRepo.setDeletionState(false, for: ids)
            } catch {
                log.error("Failed to clear deletion state for conversations \(ids): \(String(describing: error))")
            }
        }
    }

    private func markActivity(conversationId: UUID, at date: Date) {
        Task(priority: .utility) { [deps, log, conversationId, date] in
            let conversationRepo = deps.conversations
            do {
                try await conversationRepo.markActivity(conversationId: conversationId, at: date)
            } catch {
                log.error("Failed to mark activity for conversation \(conversationId): \(String(describing: error))")
            }
        }
    }

    private func updateConversationState(conversationId: UUID, state: ConversationState) {
        Task(priority: .utility) { [deps, log, conversationId, state] in
            let conversationRepo = deps.conversations
            do {
                try await conversationRepo.updateState(conversationId: conversationId, state: state)
            } catch {
                log.error("Failed to update state for conversation \(conversationId): \(String(describing: error))")
            }
        }
    }
}
