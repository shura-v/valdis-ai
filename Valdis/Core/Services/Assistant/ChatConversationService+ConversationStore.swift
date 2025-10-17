//
//  ChatConversationService+ConversationStore.swift
//  Valdis
//
//  Created by ChatGPT on 2025-09-21.
//

import Combine
import Foundation
import Logging

extension ChatConversationService {
    @MainActor
    final class ConversationStore: ObservableObject {
        @Published private(set) var state: State = .idle
        @Published private(set) var currentConversationId: UUID? {
            didSet {
                if settings.activeConversationId != currentConversationId {
                    settings.activeConversationId = currentConversationId
                }
            }
        }
        @Published private(set) var messages: [MessageSnapshot] = []
        @Published private(set) var conversationState: ConversationState = .idle

        private let conversationRepo: ConversationRepo
        private let messageRepo: MessageRepo
        private let settings: AppSettings
        private let log: Logger

        private var messagePersistenceTask: Task<Void, Never>?
        private var conversationPersistenceTask: Task<Void, Never>?
        private var messageReloadTask: Task<Void, Never>?
        private var stateLoadTask: Task<Void, Never>?

        init(
            conversationRepo: ConversationRepo,
            messageRepo: MessageRepo,
            settings: AppSettings,
            log: Logger = Logger(label: "ChatConversationService.ConversationStore")
        ) {
            self.conversationRepo = conversationRepo
            self.messageRepo = messageRepo
            self.settings = settings
            self.log = log

            let initialConversationId = settings.activeConversationId
            self.currentConversationId = initialConversationId

            if let initialConversationId {
                reloadMessages(for: initialConversationId)
                loadConversationState(for: initialConversationId)
            }
        }

        deinit {
            messagePersistenceTask?.cancel()
            conversationPersistenceTask?.cancel()
            messageReloadTask?.cancel()
            stateLoadTask?.cancel()
        }

        func setState(_ newValue: State) {
            guard state != newValue else { return }
            state = newValue
        }

        func setCurrentConversationId(_ id: UUID?) {
            guard currentConversationId != id else { return }
            currentConversationId = id
            if let id {
                reloadMessages(for: id)
                loadConversationState(for: id)
            } else {
                messageReloadTask?.cancel()
                stateLoadTask?.cancel()
                conversationState = .idle
            }
        }

        func replaceMessages(_ newMessages: [MessageSnapshot]) {
            messages = newMessages.sorted(by: Self.compareMessages)
            persistMessages(newMessages)
        }

        func clearMessages() {
            if messages.isEmpty { return }
            messages.removeAll(keepingCapacity: false)
            messageReloadTask?.cancel()
        }

        func setConversationState(_ newValue: ConversationState) {
            guard conversationState != newValue else { return }
            conversationState = newValue
            guard let id = currentConversationId else { return }
            persistConversationState(id: id, state: newValue)
        }

        func upsert(_ message: MessageSnapshot) {
            if let index = messages.firstIndex(where: { $0.id == message.id }) {
                messages[index] = message
            } else {
                messages.append(message)
            }
            messages.sort(by: Self.compareMessages)
            persistMessages([message])
        }

        func updateAssistantMessageText(id messageId: UUID, text: String) {
            guard let index = messages.firstIndex(where: { $0.id == messageId }) else { return }
            let original = messages[index]
            let updated = MessageSnapshot(
                id: original.id,
                conversationId: original.conversationId,
                seq: original.seq,
                role: original.role,
                text: text,
                createdAt: original.createdAt,
                updatedAt: Date()
            )
            messages[index] = updated
            persistMessages([updated])
        }

        func removeMessage(id messageId: UUID) {
            guard let removed = messages.first(where: { $0.id == messageId }) else { return }
            messages.removeAll(where: { $0.id == messageId })
            enqueueMessagePersistence { [messageRepo, log] in
                do {
                    try await messageRepo.delete(removed.id)
                } catch {
                    log.error("Failed to delete message \(removed.id): \(String(describing: error))")
                }
            }
        }

        var latestAssistantMessage: MessageSnapshot? {
            messages.last(where: { $0.role == .assistant })
        }

        static func compareMessages(_ lhs: MessageSnapshot, _ rhs: MessageSnapshot) -> Bool {
            if lhs.seq != rhs.seq {
                return lhs.seq < rhs.seq
            }
            if lhs.createdAt != rhs.createdAt {
                return lhs.createdAt < rhs.createdAt
            }
            return lhs.id.uuidString < rhs.id.uuidString
        }

        private func persistMessages(_ snapshots: [MessageSnapshot]) {
            guard snapshots.isEmpty == false else { return }
            enqueueMessagePersistence { [messageRepo, log, snapshots] in
                for snapshot in snapshots {
                    do {
                        try await messageRepo.upsert(snapshot.toModel())
                    } catch {
                        log.error("Failed to persist message \(snapshot.id): \(String(describing: error))")
                    }
                }
            }
        }

        private func persistConversationState(id: UUID, state: ConversationState) {
            enqueueConversationPersistence { [conversationRepo, log] in
                do {
                    try await conversationRepo.updateState(conversationId: id, state: state)
                } catch {
                    log.error("Failed to persist conversation state for \(id): \(String(describing: error))")
                }
            }
        }

        private func reloadMessages(for conversationId: UUID) {
            messageReloadTask?.cancel()
            messageReloadTask = Task { [messageRepo, log] in
                do {
                    let snapshots = try await messageRepo.orderedMessages(conversationId: conversationId)
                    await MainActor.run {
                        guard self.currentConversationId == conversationId else { return }
                        self.messages = snapshots.sorted(by: Self.compareMessages)
                    }
                } catch {
                    log.error("Failed to reload messages for \(conversationId): \(String(describing: error))")
                }
            }
        }

        private func loadConversationState(for conversationId: UUID) {
            stateLoadTask?.cancel()
            stateLoadTask = Task { [conversationRepo, log] in
                do {
                    let snapshot = try await conversationRepo.snapshot(conversationId)
                    await MainActor.run {
                        guard self.currentConversationId == conversationId else { return }
                        self.conversationState = snapshot?.state ?? .idle
                    }
                } catch {
                    log.error("Failed to load conversation state for \(conversationId): \(String(describing: error))")
                }
            }
        }

        private func enqueueMessagePersistence(_ operation: @Sendable @escaping () async -> Void) {
            let previous = messagePersistenceTask
            messagePersistenceTask = Task {
                await previous?.value
                await operation()
            }
        }

        private func enqueueConversationPersistence(_ operation: @Sendable @escaping () async -> Void) {
            let previous = conversationPersistenceTask
            conversationPersistenceTask = Task {
                await previous?.value
                await operation()
            }
        }
    }
}
