//
//  Storage.swift
//  Valdis
//
//  Created by Alexander Vlasov on 13. 8. 2025..
//

import Foundation
import SwiftData

enum StorageConfigurationName {
    static let tempLocal: String = "local-temp"
}

/// Unified application dependency container.
/// Holds services/repositories and provider factories.

struct RealtimeDependencies {
    let clientHub: ClientHub
    let socketStore: SocketStore
    let context: LLMProviderRealtimeContext
}

final class Storage: ObservableObject, @unchecked Sendable {
    // MARK: Core
    let modelContainer: ModelContainer
    /// NOTE: The container is being dissolved; avoid adding new factories or services here.
    /// Provider sessions are resolved via dedicated factories owned by the runtimes.

    init(container: ModelContainer) {
        modelContainer = container
    }

    // MARK: - Repositories (lazy — created on first access)
    lazy var providerInstances = ProviderInstanceRepo(modelContainer: modelContainer)
    lazy var roleSelection = RoleSelectionRepo(modelContainer: modelContainer)
    lazy var lastInstance = LastInstanceRepo(modelContainer: modelContainer)
    lazy var lastResource = LastResourceRepo(modelContainer: modelContainer)
    lazy var installables = InstallableResourceRepo(modelContainer: modelContainer)

    lazy var conversations = ConversationRepo(modelContainer: modelContainer)
    lazy var messages = MessageRepo(modelContainer: modelContainer)

    private func makeLLMProvider(for instance: ProviderInstance) throws -> any LLMProvider {
        let descriptor = ProviderDescriptor(
            id: instance.id,
            kind: instance.providerKind,
            baseURL: instance.baseURL,
            keychainRef: instance.keychainRef,
            connectionType: instance.connectionType,
            endpointScope: instance.endpointScope,
            authKind: instance.authKind
        )
        return try ProviderFactory.makeLLM(descriptor: descriptor)
    }

    @MainActor
    func acquireCurrentLLM(from selection: SelectionContext) -> (any LLMProvider)? {
        guard let inst = selection.llmProvider else { return nil }
        guard let provider = try? makeLLMProvider(for: inst) else { return nil }
        return provider
    }

    // MARK: - Apply & remember (single entry point for UI)
    /// Applies a selection for the given capability and synchronously updates LastInstance/LastResource.
    /// - Parameters:
    ///   - capability: Role (.llm / .stt / .tts).
    ///   - providerKind: Hint to resolve LastInstance if no active selection exists yet.
    ///   - instanceId: If provided, use this instance; otherwise use active RoleSelection or LastInstance for the given `providerKind`.
    ///   - resourceID: If `nil` — do not change the resource; if an empty string `""` — clear the resource.
    ///   - params: If `nil` — do not change parameters; otherwise repositories will JSON-encode them.
    ///   - clearParams: If `true` — clear parameters (empty JSON), regardless of `params`.
    func applySelection(
        capability: Capability,
        providerKind: ProviderKind,
        instanceId: UUID,
        resourceID: String? = nil,
        params: (any Encodable & Sendable)? = nil,
        clearParams: Bool = false
    ) async {
        await roleSelection.apply(
            capability: capability,
            instanceId: instanceId,
            resourceID: resourceID,
            params: params,
            clearParams: clearParams
        )

        let kind = await providerInstances.getKind(id: instanceId) ?? providerKind

        await lastInstance.upsert(
            capability: capability,
            providerKind: kind,
            lastInstanceId: instanceId
        )

        if let r = resourceID {
            await lastResource.upsert(
                instanceId: instanceId,
                resourceID: r,
                params: params,
                clearParams: clearParams
            )
        }
    }
}

// MARK: - Temp storage

extension Storage {
    enum TempStorageError: Error, Equatable {
        case identifierMismatch(expected: UUID, actual: UUID)
    }

    private func performTransaction(_ operation: (ModelContext) throws -> Void) throws {
        let context = ModelContext(modelContainer)
        context.autosaveEnabled = false
        try context.transaction {
            try operation(context)
            if context.hasChanges {
                try context.save()
            }
        }
    }

    func createTempConversation(_ snapshot: TempConversationSnapshot) async throws {
        try performTransaction { context in
            let fetch = FetchDescriptor<TempConversation>(predicate: #Predicate { $0.id == snapshot.id })
            if try context.fetch(fetch).isEmpty {
                context.insert(snapshot.toModel())
            }
        }
    }

    func createTempMessage(_ snapshot: TempMessageSnapshot) async throws {
        try performTransaction { context in
            let fetch = FetchDescriptor<TempMessage>(predicate: #Predicate { $0.id == snapshot.id })
            if try context.fetch(fetch).isEmpty {
                context.insert(snapshot.toModel())
            }
        }
    }

    func deleteTempConversation(_ id: UUID) async throws {
        try performTransaction { context in
            let fetch = FetchDescriptor<TempConversation>(predicate: #Predicate { $0.id == id })
            if let record = try context.fetch(fetch).first {
                context.delete(record)
            }
        }
    }

    func deleteTempMessage(_ id: UUID) async throws {
        try performTransaction { context in
            let fetch = FetchDescriptor<TempMessage>(predicate: #Predicate { $0.id == id })
            if let record = try context.fetch(fetch).first {
                context.delete(record)
            }
        }
    }

    func promoteTempConversation(
        temp: TempConversationSnapshot,
        durable: ConversationSnapshot
    ) async throws {
        guard temp.id == durable.id else {
            assertionFailure("Temp conversation id \(temp.id) must match durable id \(durable.id)")
            throw TempStorageError.identifierMismatch(expected: temp.id, actual: durable.id)
        }

        try performTransaction { context in
            let tempFetch = FetchDescriptor<TempConversation>(predicate: #Predicate { $0.id == temp.id })
            if let record = try context.fetch(tempFetch).first {
                context.delete(record)
            }

            let durableFetch = FetchDescriptor<Conversation>(predicate: #Predicate { $0.id == durable.id })
            if let existing = try context.fetch(durableFetch).first {
                existing.title = durable.title
                existing.createdAt = durable.createdAt
                existing.lastActivityAt = durable.lastActivityAt
                existing.state = durable.state
                existing.isDeleted = durable.isDeleted
            } else {
                context.insert(durable.toModel())
            }
        }
    }

    func promoteTempMessage(
        temp: TempMessageSnapshot,
        durable: MessageSnapshot
    ) async throws {
        guard temp.id == durable.id else {
            assertionFailure("Temp message id \(temp.id) must match durable id \(durable.id)")
            throw TempStorageError.identifierMismatch(expected: temp.id, actual: durable.id)
        }

        try performTransaction { context in
            let tempFetch = FetchDescriptor<TempMessage>(predicate: #Predicate { $0.id == temp.id })
            if let record = try context.fetch(tempFetch).first {
                context.delete(record)
            }

            let durableFetch = FetchDescriptor<Message>(predicate: #Predicate { $0.id == durable.id })
            if let existing = try context.fetch(durableFetch).first {
                existing.conversationId = durable.conversationId
                existing.role = durable.role
                existing.text = durable.text
                existing.seq = durable.seq
                existing.isDeleted = durable.isDeleted
                existing.createdAt = durable.createdAt
                existing.updatedAt = durable.updatedAt
            } else {
                let model = durable.toModel()
                try assignSequenceIfNeeded(model, in: context)
                context.insert(model)
            }
        }
    }

    private func assignSequenceIfNeeded(_ message: Message, in context: ModelContext) throws {
        guard message.seq == 0 else { return }
        var fetch = FetchDescriptor<Message>(
            predicate: #Predicate { $0.conversationId == message.conversationId },
            sortBy: [SortDescriptor(\.seq, order: .reverse)]
        )
        fetch.fetchLimit = 1
        let current = try context.fetch(fetch).first?.seq ?? 0
        message.seq = current + 1
    }
}
