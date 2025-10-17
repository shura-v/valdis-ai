//
//  ChatConversationService.swift
//  Valdis
//
//  Created by super on 21.09.2025.
//

import SwiftUI
import Combine
import Foundation
import Logging

@MainActor
final class ChatConversationService: ObservableObject {
    private let conversationStore: ConversationStore
    private let chatListService: ChatListService
    private let selection: SelectionContext
    private let conversationRepo: ConversationRepo
    private let messageRepo: MessageRepo
    private let log: Logger
    private let persistenceCoordinator: ConversationPersistenceCoordinator
    private var persistenceTask: Task<Void, Never>?

    var state: State { conversationStore.state }
    var currentConversationId: UUID? { conversationStore.currentConversationId }
    var messages: [MessageSnapshot] { conversationStore.messages }
    var conversationState: ConversationState { conversationStore.conversationState }

    private let agent: RealtimeAgent
    private var hasRequestedPrimarySync = false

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

    private var pendingHistoryRequest: PendingHistoryRequest?
    private var pendingConversationCreations: Set<UUID> = []
    private var outgoingMessageBuffer: [UUID: BufferedMessage] = [:]
    private var outgoingMessageBufferSequence = 0
    private var shouldFlushBufferAfterHistory = false
    init(
        agent: RealtimeAgent,
        conversationRepo: ConversationRepo,
        messageRepo: MessageRepo,
        conversationStore: ConversationStore,
        chatListService: ChatListService,
        selection: SelectionContext
    ) {
        self.agent = agent
        self.conversationRepo = conversationRepo
        self.messageRepo = messageRepo
        self.conversationStore = conversationStore
        self.chatListService = chatListService
        self.selection = selection
        let logger = Logger(label: "ChatConversationService")
        self.log = logger
        self.persistenceCoordinator = ConversationPersistenceCoordinator(
            conversationRepo: conversationRepo,
            messageRepo: messageRepo,
            log: logger
        )
        conversationStore.setMessagePersistenceFilter { [persistenceCoordinator] conversationId in
            await persistenceCoordinator.canPersistMessages(conversationId: conversationId)
        }
    }

    func setConversationId(_ id: UUID?) {
        guard id != conversationStore.currentConversationId else { return }

        conversationStore.clearMessages()
        conversationStore.setCurrentConversationId(id)

        if let id {
            conversationStore.setState(.loading)
            conversationStore.setConversationState(.idle)
            subscribe(to: id, after: nil)
            requestHistory(for: id)
        } else {
            conversationStore.setState(.idle)
            conversationStore.setConversationState(.idle)
            sendConversationSubscribe(conversationId: nil, after: nil)
        }
    }

    func sendText(_ text: String) {
        let userMessageId = UUID()
        let now = Date()
        var conversationId = conversationStore.currentConversationId
        if conversationId == nil {
            let newConversationId = UUID()
            conversationStore.clearMessages()
            conversationStore.setCurrentConversationId(newConversationId)
            conversationStore.setState(.idle)
            conversationStore.setConversationState(.idle)
            conversationId = newConversationId
            ensureConversationCreation(for: newConversationId)
        }

        guard let conversationId else { return }

        let snapshotConversationId = conversationId
        let nextSeq = (conversationStore.messages.map(\.seq).max() ?? 0) + 1
        let normalizedText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard normalizedText.isEmpty == false else { return }

        let messagePayload = ProviderResponseCreateEvent.Message(text: normalizedText, id: userMessageId)

        let userSnapshot = MessageSnapshot(
            id: userMessageId,
            conversationId: snapshotConversationId,
            seq: nextSeq,
            role: .user,
            text: messagePayload.text,
            createdAt: now,
            updatedAt: now
        )

        conversationStore.upsert(userSnapshot)
        conversationStore.setConversationState(.streaming)

        chatListService.setState(.sending, for: conversationId)

        storeBufferedMessage(messagePayload, conversationId: conversationId)
        flushBufferedMessages()
    }

    func retryActiveInference() {
        guard agent.connectionState == .connected else { return }
        guard let conversationId = conversationStore.currentConversationId else { return }

        chatListService.setState(.sending, for: conversationId)
        conversationStore.setConversationState(.streaming)

        flushBufferedMessages(forcingConversations: [conversationId])
    }

    func requestHistoryForCurrentConversation(shouldFlush: Bool) {
        guard agent.connectionState == .connected else { return }
        guard let conversationId = conversationStore.currentConversationId else {
            if shouldFlush {
                flushBufferedMessages()
            }
            return
        }

        guard pendingConversationCreations.contains(conversationId) == false else { return }

        shouldFlushBufferAfterHistory = shouldFlush
        let lastAckedSeq = lastAcknowledgedSequence(for: conversationId)
        subscribe(to: conversationId, after: lastAckedSeq)
        if let pending = pendingHistoryRequest,
           pending.conversationId == conversationId,
           pending.fromSeq == lastAckedSeq {
            return
        }
        requestHistory(for: conversationId, since: lastAckedSeq)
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

    private func storeBufferedMessage(_ message: ProviderResponseCreateEvent.Message, conversationId: UUID) {
        outgoingMessageBufferSequence += 1
        outgoingMessageBuffer[message.id] = BufferedMessage(
            conversationId: conversationId,
            payload: message,
            order: outgoingMessageBufferSequence
        )
    }

    private func ensureConversationCreation(for conversationId: UUID) {
        let (inserted, _) = pendingConversationCreations.insert(conversationId)
        if inserted {
            objectWillChange.send()
        }
        guard agent.connectionState == .connected else { return }
        sendConversationCreate(conversationId: conversationId)
    }

    private func sendConversationCreate(conversationId: UUID) {
        let event = ConversationCreateEvent(conversation_id: conversationId)
        agent.send(event: event)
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

    private func flushBufferedMessages(forcingConversations forcedConversationIds: [UUID] = []) {
        guard agent.connectionState == .connected else { return }
        var grouped = Dictionary(grouping: outgoingMessageBuffer.values, by: { $0.conversationId })
        for conversationId in forcedConversationIds {
            if grouped[conversationId] == nil {
                grouped[conversationId] = []
            }
        }
        for (conversationId, bufferedMessages) in grouped {
            guard pendingConversationCreations.contains(conversationId) == false else { continue }
            let messages = bufferedMessages
                .sorted(by: { $0.order < $1.order })
                .map(\.payload)

            let snapshot = selection.llm
            let model = snapshot?.resourceID ?? ""
            let params = snapshot?.params
            let event = ProviderResponseCreateEvent(
                conversation_id: conversationId,
                messages: messages,
                model: model,
                params: params
            )
            agent.send(event: event)
        }
    }

    private func lastAcknowledgedSequence(for conversationId: UUID) -> Int? {
        let pendingIds = Set(
            outgoingMessageBuffer
                .values
                .filter { $0.conversationId == conversationId }
                .map { $0.payload.id }
        )
        return conversationStore.messages
            .filter { $0.conversationId == conversationId && pendingIds.contains($0.id) == false }
            .map(\.seq)
            .max()
    }

    func handleAgentOpened() {
        guard agent.connectionState == .connected else { return }

        startPrimarySyncIfNeeded()
        requestHistoryForCurrentConversation(shouldFlush: true)
        for conversationId in pendingConversationCreations {
            sendConversationCreate(conversationId: conversationId)
        }
    }

    func handleAgentClosed() {
        conversationStore.setState(.idle)
        pendingHistoryRequest = nil
        shouldFlushBufferAfterHistory = false
        chatListService.resetForDisconnect()
        hasRequestedPrimarySync = false
    }

    private func subscribe(to conversationId: UUID, after seq: Int?) {
        sendConversationSubscribe(conversationId: conversationId, after: seq)
    }

    private func sendConversationSubscribe(conversationId: UUID?, after: Int?) {
        let event = ConversationSubscribeEvent(
            conversation_id: conversationId,
            after_seq: after
        )
        agent.send(event: event)
    }

    func handleAgentEvent(_ event: RealtimeEvent) {
        switch type(of: event).eventType {
        case .conversationCreated:
            guard let created = event as? ConversationCreatedEvent else { return }
            chatListService.handleConversationCreated(created)
            let conversationId = created.conversation_id
            allowPersistence(for: [conversationId])
            if let dto = created.conversation {
                persistConversations([dto])
            }
            let wasPendingCreation: Bool
            if pendingConversationCreations.remove(conversationId) != nil {
                wasPendingCreation = true
                objectWillChange.send()
            } else {
                wasPendingCreation = false
            }

            if wasPendingCreation {
                subscribe(to: conversationId, after: nil)
                if conversationStore.currentConversationId == conversationId {
                    conversationStore.setState(.idle)
                    refreshComposerState()
                }
            } else if conversationStore.currentConversationId == nil
                        || conversationStore.currentConversationId == conversationId {
                conversationStore.setCurrentConversationId(conversationId)
                conversationStore.setState(.loading)
                subscribe(to: conversationId, after: nil)
                requestHistory(for: conversationId)
                refreshComposerState()
            }

            flushBufferedMessages()
        case .conversationUpdated:
            guard let updated = event as? ConversationUpdatedEvent else { return }
            chatListService.handleConversationUpdated(updated)
            allowPersistence(for: [updated.conversation.id])
            persistConversations([updated.conversation])
            if updated.conversation_id == conversationStore.currentConversationId {
                conversationStore.setConversationState(updated.conversation.state)
            }
        case .conversationHistoryResponse:
            guard let result = event as? ConversationHistoryResponseEvent else { return }
            guard let pending = pendingHistoryRequest, result.request_id == pending.id else { return }
            pendingHistoryRequest = nil
            guard result.conversation_id == conversationStore.currentConversationId else { return }
            persistMessages(result.messages)
            let snapshots = result.messages
                .map { $0.toSnapshot() }
                .sorted(by: ConversationStore.compareMessages)
            let deliveredIDs = result.messages
                .map(\.id)
                .filter { outgoingMessageBuffer[$0] != nil }
            if deliveredIDs.isEmpty == false {
                discardBufferedMessages(withIDs: deliveredIDs)
            }
            if pending.fromSeq == nil {
                conversationStore.replaceMessages(snapshots)
            } else {
                for message in snapshots {
                    conversationStore.upsert(message)
                }
            }
            if let lastAckedSeq = lastAcknowledgedSequence(for: result.conversation_id) {
                subscribe(to: result.conversation_id, after: lastAckedSeq)
            } else {
                subscribe(to: result.conversation_id, after: nil)
            }
            conversationStore.setState(.idle)
            conversationStore.setConversationState(.idle)
            refreshComposerState()
            if shouldFlushBufferAfterHistory {
                shouldFlushBufferAfterHistory = false
                flushBufferedMessages()
            }
        case .conversationMessageCreated:
            guard let created = event as? ConversationMessageCreatedEvent else { return }
            removeBufferedMessage(id: created.message.id)
            chatListService.handleConversationMessageCreated(created)
            persistMessages([created.message])
            guard created.conversation_id == conversationStore.currentConversationId else { return }
            conversationStore.upsert(created.message.toSnapshot())
            refreshComposerState()
        case .conversationMessageIgnored:
            guard let ignored = event as? ConversationMessageIgnoredEvent else { return }
            removeBufferedMessage(id: ignored.message_id)
        case .conversationMessageUpdated:
            guard let updated = event as? ConversationMessageUpdatedEvent else { return }
            chatListService.handleConversationMessageUpdated(updated)
            persistMessages([updated.message])
            guard updated.conversation_id == conversationStore.currentConversationId else { return }
            let message = updated.message.toSnapshot()
            conversationStore.upsert(message)
            refreshComposerState()
        case .conversationDeleted:
            guard let deleted = event as? ConversationDeletedEvent else { return }
            chatListService.handleConversationDeleted(deleted.conversation_id)
            handleConversationDeleted(deleted.conversation_id)
            deleteConversationData(deleted.conversation_id)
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
                if pending.conversationId == conversationStore.currentConversationId,
                   conversationStore.state == .loading {
                    conversationStore.setState(.error(err.error.humanMessage()))
                    refreshComposerState()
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
                if pendingConversationCreations.remove(conversationId) != nil {
                    objectWillChange.send()
                }
                outgoingMessageBuffer = outgoingMessageBuffer.filter { $0.value.conversationId != conversationId }
                chatListService.setState(.idle, for: conversationId)
                if conversationStore.currentConversationId == conversationId {
                    conversationStore.setConversationState(.error(err.error.humanMessage()))
                    refreshComposerState()
                }
                return
            }
            if conversationStore.state == .loading {
                conversationStore.setState(.error(err.error.humanMessage()))
                refreshComposerState()
            }
        case .conversationListResponse:
            guard let result = event as? ConversationListResponseEvent else { return }
            chatListService.handleConversationListResponse(result)
            allowPersistence(for: result.conversations.map(\.id))
            persistConversations(result.conversations)
        default:
            break
        }
    }

    private func handleConversationDeleted(_ id: UUID) {
        outgoingMessageBuffer = outgoingMessageBuffer.filter { _, buffered in
            buffered.conversationId != id
        }

        if pendingConversationCreations.remove(id) != nil {
            objectWillChange.send()
        }

        if conversationStore.currentConversationId == id {
            conversationStore.setCurrentConversationId(nil)
            conversationStore.clearMessages()
            conversationStore.setState(.idle)
            conversationStore.setConversationState(.idle)
        }

        refreshComposerState()
    }

    private func startPrimarySyncIfNeeded() {
        guard hasRequestedPrimarySync == false else { return }
        hasRequestedPrimarySync = true
        chatListService.loadConversationListIfNeeded()
    }

    private func persistConversations(_ dtos: [ConversationDTO]) {
        guard dtos.isEmpty == false else { return }
        enqueuePersistenceWork { [persistenceCoordinator] in
            await persistenceCoordinator.importConversations(dtos)
        }
    }

    private func persistMessages(_ dtos: [MessageDTO]) {
        guard dtos.isEmpty == false else { return }
        enqueuePersistenceWork { [persistenceCoordinator] in
            await persistenceCoordinator.importMessages(dtos)
        }
    }

    private func deleteConversationData(_ id: UUID) {
        enqueuePersistenceWork { [persistenceCoordinator] in
            await persistenceCoordinator.deleteConversation(id)
        }
    }

    private func allowPersistence(for ids: [UUID]) {
        guard ids.isEmpty == false else { return }
        enqueuePersistenceWork { [persistenceCoordinator] in
            await persistenceCoordinator.allowConversations(ids)
        }
    }

    private func enqueuePersistenceWork(_ operation: @Sendable @escaping () async -> Void) {
        let previous = persistenceTask
        persistenceTask = Task(priority: .utility) {
            await previous?.value
            await operation()
        }
    }

    private func refreshComposerState() {
        // Composer state no longer tracks responding flags.
    }
}

private actor ConversationPersistenceCoordinator {
    private let conversationRepo: ConversationRepo
    private let messageRepo: MessageRepo
    private let log: Logger
    private var deletedConversationIds: Set<UUID> = []

    init(conversationRepo: ConversationRepo, messageRepo: MessageRepo, log: Logger) {
        self.conversationRepo = conversationRepo
        self.messageRepo = messageRepo
        self.log = log
    }

    func allowConversations(_ ids: [UUID]) async {
        guard ids.isEmpty == false else { return }
        do {
            try await conversationRepo.setDeletionState(false, for: ids)
        } catch {
            log.error("Failed to clear deletion flag for conversations \(ids): \(String(describing: error))")
        }
        for id in ids {
            deletedConversationIds.remove(id)
        }
    }

    func canPersistMessages(conversationId: UUID) async -> Bool {
        await shouldAllowPersistence(for: conversationId)
    }

    func importConversations(_ dtos: [ConversationDTO]) async {
        guard dtos.isEmpty == false else { return }
        var filtered: [ConversationDTO] = []
        var cache: [UUID: Bool] = [:]
        for dto in dtos {
            if let cached = cache[dto.id] {
                if cached { filtered.append(dto) }
                continue
            }
            let allow = await shouldAllowPersistence(for: dto.id)
            cache[dto.id] = allow
            if allow { filtered.append(dto) }
        }
        guard filtered.isEmpty == false else { return }
        do {
            try await conversationRepo.importConversations(filtered)
        } catch {
            log.error("Failed to import conversations: \(String(describing: error))")
        }
    }

    func importMessages(_ dtos: [MessageDTO]) async {
        guard dtos.isEmpty == false else { return }
        var filtered: [MessageDTO] = []
        var cache: [UUID: Bool] = [:]
        for dto in dtos {
            let conversationId = dto.conversation_id
            if let cached = cache[conversationId] {
                if cached { filtered.append(dto) }
                continue
            }
            let allow = await shouldAllowPersistence(for: conversationId)
            cache[conversationId] = allow
            if allow { filtered.append(dto) }
        }
        guard filtered.isEmpty == false else { return }
        do {
            try await messageRepo.importMessages(filtered)
        } catch {
            log.error("Failed to import messages: \(String(describing: error))")
        }
    }

    func deleteConversation(_ id: UUID) async {
        deletedConversationIds.insert(id)
        do {
            try await messageRepo.deleteConversation(id)
        } catch {
            log.error("Failed to delete messages for conversation \(id): \(String(describing: error))")
        }
        do {
            _ = try await conversationRepo.delete(id)
        } catch {
            log.error("Failed to delete conversation \(id): \(String(describing: error))")
        }
    }

    private func shouldAllowPersistence(for conversationId: UUID) async -> Bool {
        if deletedConversationIds.contains(conversationId) {
            return false
        }
        do {
            if try await conversationRepo.isMarkedDeleted(conversationId) {
                deletedConversationIds.insert(conversationId)
                return false
            }
        } catch {
            log.error("Failed to fetch deletion state for conversation \(conversationId): \(String(describing: error))")
        }
        return true
    }
}
