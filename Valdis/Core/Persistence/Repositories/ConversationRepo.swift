//
//  ConversationRepo.swift
//  Valdis
//
//  Created by super on 01.09.2025.
//


import Foundation
import Logging
import SwiftData


@ModelActor
actor ConversationRepo: Sendable {
    private let logger = Logger(label: "ConversationRepo")
    private typealias Observer = AsyncStream<ConversationSnapshot?>.Continuation
    private var observers: [UUID: [UUID: Observer]] = [:]

    func importConversation(_ dto: ConversationDTO, stateOnly: Bool = false) async throws {
        try modelContext.transaction {
            _ = try Self.apply(dto: dto, stateOnly: stateOnly, in: modelContext)
            if modelContext.hasChanges {
                try modelContext.save()
            }
        }
        notifyObservers(id: dto.id)
    }

    func importConversations(_ dtos: [ConversationDTO]) async throws {
        guard dtos.isEmpty == false else { return }
        try modelContext.transaction {
            for dto in dtos {
                _ = try Self.apply(dto: dto, in: modelContext)
            }
            if modelContext.hasChanges {
                try modelContext.save()
            }
        }
        for dto in dtos {
            notifyObservers(id: dto.id)
        }
    }

    func upsert(_ value: Conversation) async throws {
        try await upsert(value.toSnapshot())
    }

    func upsert(_ value: ConversationSnapshot) async throws {
        let targetId = value.id
        let fetch = FetchDescriptor<Conversation>(
            predicate: #Predicate { $0.id == targetId && $0.isSoftDeleted == false }
        )
        if let existing = try modelContext.fetch(fetch).first {
            existing.title = value.title
            existing.createdAt = value.createdAt
            existing.lastActivityAt = value.lastActivityAt
            existing.lastErrorMessage = value.lastErrorMessage
            existing.lastAppErrorCodeRaw = value.lastAppErrorCode?.stableCode ?? ""
            existing.state = value.state
            existing.isSoftDeleted = value.isDeleted
            try modelContext.save()
        } else {
            let conversation = Conversation(
                id: value.id,
                title: value.title,
                createdAt: value.createdAt,
                lastActivityAt: value.lastActivityAt,
                lastErrorMessage: value.lastErrorMessage,
                lastAppErrorCode: value.lastAppErrorCode,
                state: value.state,
                isSoftDeleted: value.isDeleted
            )
            modelContext.insert(conversation)
            try modelContext.save()
        }
        notifyObservers(id: value.id)
    }

    func create(
        title: String? = nil,
        createdAt: Date = Date(),
        state: ConversationState = .idle
    ) async throws -> UUID {
        let conversation = Conversation(
            id: UUID(),
            title: title,
            createdAt: createdAt,
            lastActivityAt: createdAt,
            lastErrorMessage: "",
            state: state,
            isSoftDeleted: false
        )
        modelContext.insert(conversation)
        try modelContext.save()
        let id = conversation.id
        notifyObservers(id: id)
        return id
    }

    func create(
        id: UUID,
        title: String? = nil,
        createdAt: Date = Date(),
        state: ConversationState = .idle
    ) async throws {
        if try await find(id) != nil {
            return
        }

        let conversation = Conversation(
            id: id,
            title: title,
            createdAt: createdAt,
            lastActivityAt: createdAt,
            lastErrorMessage: "",
            state: state,
            isSoftDeleted: false
        )
        modelContext.insert(conversation)
        try modelContext.save()
        notifyObservers(id: id)
    }

    @discardableResult
    func rename(_ id: UUID, title: String?) async throws -> ConversationSnapshot? {
        let fetch = FetchDescriptor<Conversation>(
            predicate: #Predicate { $0.id == id && $0.isSoftDeleted == false }
        )
        guard let conversation = try modelContext.fetch(fetch).first else {
            return nil
        }

        conversation.title = title
        try modelContext.save()

        notifyObservers(id: id)
        return conversation.toSnapshot()
    }

    @discardableResult
    func delete(_ id: UUID) async throws -> ConversationSnapshot? {
        let fetch = FetchDescriptor<Conversation>(predicate: #Predicate { $0.id == id })
        guard let conversation = try modelContext.fetch(fetch).first else {
            logger.info(
                "Conversation delete skipped: not found",
                metadata: ["conversationId": .string(id.uuidString)]
            )
            return nil
        }

        if conversation.isSoftDeleted == false {
            conversation.isSoftDeleted = true
            try modelContext.save()
            logger.info(
                "Conversation soft deleted",
                metadata: ["conversationId": .string(id.uuidString)]
            )
        }
        notifyObservers(id: id)
        return conversation.toSnapshot()
    }

    func find(_ id: UUID) async throws -> Conversation? {
        let fetch = FetchDescriptor<Conversation>(
            predicate: #Predicate { $0.id == id && $0.isSoftDeleted == false }
        )
        return try modelContext.fetch(fetch).first
    }

    func snapshot(_ id: UUID) async throws -> ConversationSnapshot? {
        let fetch = FetchDescriptor<Conversation>(
            predicate: #Predicate { $0.id == id && $0.isSoftDeleted == false }
        )
        return try modelContext.fetch(fetch).first?.toSnapshot()
    }

    func deletionState(for id: UUID) async throws -> Bool? {
        let fetch = FetchDescriptor<Conversation>(predicate: #Predicate { $0.id == id })
        return try modelContext.fetch(fetch).first?.isSoftDeleted
    }

    func listOrderedByActivity() async throws -> [ConversationSnapshot] {
        let fetch = FetchDescriptor<Conversation>(
            predicate: #Predicate { $0.isSoftDeleted == false },
            sortBy: [
                SortDescriptor(\Conversation.lastActivityAt, order: .reverse),
                SortDescriptor(\Conversation.createdAt, order: .reverse)
            ]
        )
        return try modelContext.fetch(fetch).map { $0.toSnapshot() }
    }

    func markActivity(conversationId: UUID, at date: Date) async throws {
        let fetch = FetchDescriptor<Conversation>(
            predicate: #Predicate { $0.id == conversationId && $0.isSoftDeleted == false }
        )
        if let existing = try modelContext.fetch(fetch).first {
            existing.lastActivityAt = date
            try modelContext.save()
        }
    }

    func updateState(
        conversationId: UUID,
        state: ConversationState,
        lastErrorMessage: String? = nil,
        lastAppErrorCode: AppErrorCode? = nil
    ) async throws {
        let fetch = FetchDescriptor<Conversation>(
            predicate: #Predicate { $0.id == conversationId && $0.isSoftDeleted == false }
        )
        if let existing = try modelContext.fetch(fetch).first {
            existing.state = state
            switch state {
            case .error:
                existing.lastAppErrorCodeRaw = lastAppErrorCode?.stableCode ?? ""
                if let message = lastErrorMessage?.trimmingCharacters(in: .whitespacesAndNewlines) {
                    existing.lastErrorMessage = message
                }
            case .idle, .streaming:
                existing.lastErrorMessage = ""
                existing.lastAppErrorCodeRaw = ""
            }
            try modelContext.save()
        }
        notifyObservers(id: conversationId)
    }

    func resetStreamingState(conversationId: UUID) throws -> ConversationSnapshot? {
        let fetch = FetchDescriptor<Conversation>(
            predicate: #Predicate { $0.id == conversationId && $0.isSoftDeleted == false }
        )
        guard let conversation = try modelContext.fetch(fetch).first, conversation.state == .streaming else { return nil }
        conversation.state = .idle
        conversation.lastErrorMessage = ""
        conversation.lastAppErrorCodeRaw = ""
        try modelContext.save()
        let snapshot = conversation.toSnapshot()
        notifyObservers(id: conversationId, snapshot: snapshot)
        return snapshot
    }

    func resetStreamingStates() async throws {
        let streamingStateRaw = ConversationStateCase.streaming.rawValue
        let fetch = FetchDescriptor<Conversation>(
            predicate: #Predicate {
                $0.isSoftDeleted == false && $0.stateRaw == streamingStateRaw
            }
        )
        let conversations = try modelContext.fetch(fetch)
        guard conversations.isEmpty == false else { return }
        for conversation in conversations {
            conversation.state = .error
            conversation.lastErrorMessage = ""
            conversation.lastAppErrorCodeRaw = AppErrorCode.inference(.streamEndedEarly).stableCode
        }
        try modelContext.save()
    }

    func setDeletionState(_ isDeleted: Bool, for ids: [UUID]) async throws {
        guard ids.isEmpty == false else { return }
        try modelContext.transaction {
            var didChange = false
            for id in ids {
                let fetch = FetchDescriptor<Conversation>(predicate: #Predicate { $0.id == id })
                if let conversation = try modelContext.fetch(fetch).first,
                   conversation.isSoftDeleted != isDeleted {
                    conversation.isSoftDeleted = isDeleted
                    didChange = true
                }
            }
            if didChange, modelContext.hasChanges {
                try modelContext.save()
            }
        }
        for id in ids {
            notifyObservers(id: id)
        }
    }

    private static func apply(dto: ConversationDTO, stateOnly: Bool = false, in context: ModelContext) throws -> Bool {
        let fetch = FetchDescriptor<Conversation>(predicate: #Predicate { $0.id == dto.id })
        if let existing = try context.fetch(fetch).first {
            var didChange = false
            if existing.lastErrorMessage != dto.last_error_message {
                existing.lastErrorMessage = dto.last_error_message
                didChange = true
            }
            let dtoAppErrorCodeRaw = dto.last_app_error_code ?? ""
            if existing.lastAppErrorCodeRaw != dtoAppErrorCodeRaw {
                existing.lastAppErrorCodeRaw = dtoAppErrorCodeRaw
                didChange = true
            }
            if existing.state != dto.state {
                existing.state = dto.state
                didChange = true
            }
            guard !stateOnly else { return didChange }
            if existing.title != dto.title {
                existing.title = dto.title
                didChange = true
            }
            if existing.createdAt != dto.created_at {
                existing.createdAt = dto.created_at
                didChange = true
            }
            if existing.lastActivityAt != dto.last_activity_at {
                existing.lastActivityAt = dto.last_activity_at
                didChange = true
            }
            if existing.isSoftDeleted != dto.is_deleted {
                existing.isSoftDeleted = dto.is_deleted
                didChange = true
            }
            return didChange
        }

        let conversation = Conversation(
            id: dto.id,
            title: dto.title,
            createdAt: dto.created_at,
            lastActivityAt: dto.last_activity_at,
            lastErrorMessage: dto.last_error_message,
            lastAppErrorCode: dto.last_app_error_code.flatMap(AppErrorCode.init(stableCode:)),
            state: dto.state,
            isSoftDeleted: dto.is_deleted
        )
        context.insert(conversation)
        return true
    }

    func observe(id: UUID, replayCurrent: Bool) -> AsyncStream<ConversationSnapshot?> {
        AsyncStream { continuation in
            let token = UUID()
            var conversationObservers = observers[id] ?? [:]
            conversationObservers[token] = continuation
            observers[id] = conversationObservers

            if replayCurrent {
                continuation.yield(snapshotSync(id))
            }

            continuation.onTermination = { [weak self] _ in
                Task { await self?.removeObserver(id: id, token: token) }
            }
        }
    }
}

private extension ConversationRepo {
    func removeObserver(id: UUID, token: UUID) {
        guard var conversationObservers = observers[id] else { return }
        conversationObservers[token] = nil
        observers[id] = conversationObservers.isEmpty ? nil : conversationObservers
    }

    func notifyObservers(id: UUID, snapshot: ConversationSnapshot? = nil) {
        guard let conversationObservers = observers[id], conversationObservers.isEmpty == false else { return }
        let snapshot = snapshot ?? snapshotSync(id)
        for continuation in conversationObservers.values {
            continuation.yield(snapshot)
        }
    }

    func snapshotSync(_ id: UUID) -> ConversationSnapshot? {
        let fetch = FetchDescriptor<Conversation>(
            predicate: #Predicate { $0.id == id && $0.isSoftDeleted == false }
        )
        return try? modelContext.fetch(fetch).first?.toSnapshot()
    }
}
