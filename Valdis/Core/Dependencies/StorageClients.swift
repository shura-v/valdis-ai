//
//  StorageClients.swift
//  Valdis
//
//  Created by ChatGPT on 2025-10-30.
//

import ComposableArchitecture
import Foundation
import Logging
import XCTestDynamicOverlay

private let storageSelectionLogger = Logger(label: "Storage.Selection")

struct StorageClient: Sendable {
    var selections: StorageSelectionClient
    var providerInstances: StorageProviderInstancesClient
    var installables: StorageInstallablesClient
    var conversations: StorageConversationsClient
    var tempHistory: StorageTempHistoryClient
}

struct StorageSelectionClient: Sendable {
    var apply: @Sendable (StorageSelectionWrite) async -> Void
    var snapshot: @Sendable (_ capability: Capability) async -> RoleSelectionRecord?
    var observe: @Sendable (_ capability: Capability, _ replayCurrent: Bool) async -> AsyncStream<RoleSelectionRecord?>
}

struct StorageSelectionWrite: Equatable, Sendable {
    var capability: Capability
    var providerKind: ProviderKind
    var instanceId: UUID
    var resourceID: String?
    var params: StorageSelectionParams
    var clearParams: Bool
}

enum StorageSelectionParams: Equatable, Sendable {
    case none
    case llm(LLMParams?)
    case ttsVoice(TTSParams?)
}

struct StorageProviderInstancesClient: Sendable {
    var list: @Sendable (_ capability: Capability) async -> [ProviderSnapshot]
    var edit: @Sendable (StorageProviderInstanceEdit) async -> UUID?
    var snapshot: @Sendable (UUID) async -> ProviderSnapshot?
    var kind: @Sendable (UUID) async -> ProviderKind?
    var observe: @Sendable (_ capability: Capability, _ replayCurrent: Bool) async -> AsyncStream<[ProviderSnapshot]>
}

struct StorageProviderInstanceEdit: Equatable, Sendable {
    var id: UUID
    var baseURL: String?
    var authKind: AuthKind? = nil
    var secret: String?
    var secretSynchronizable: Bool?
}

struct StorageInstallablesClient: Sendable {
    var edit: @Sendable (StorageInstallableEdit) async -> Void
    var delete: @Sendable (StorageInstallableDelete) async -> Bool
    var localURL: @Sendable (_ capability: Capability, _ kind: ProviderKind, _ resourceID: String) async -> URL?
    var observe: @Sendable (_ capability: Capability, _ replayCurrent: Bool) async -> AsyncStream<[InstallableResourceSnapshot]>
}

struct StorageTempHistoryClient: Sendable {
    var createConversation: @Sendable (TempConversationSnapshot) async throws -> Void
    var createMessage: @Sendable (TempMessageSnapshot) async throws -> Void
    var promoteConversation: @Sendable (TempConversationSnapshot, ConversationSnapshot) async throws -> Void
    var promoteMessage: @Sendable (TempMessageSnapshot, MessageSnapshot) async throws -> MessagePromotionResult
    var hasPendingMessages: @Sendable (UUID) async throws -> Bool
    var pendingMessages: @Sendable (UUID) async throws -> [TempMessageSnapshot]
    var markMessagesAcknowledged: @Sendable ([UUID]) async throws -> Void
    var deleteConversation: @Sendable (UUID) async throws -> Void
    var deleteMessage: @Sendable (UUID) async throws -> Void
}

struct StorageConversationsClient: Sendable {
    var importConversation: @Sendable (ConversationDTO) async throws -> Void
    var importConversations: @Sendable ([ConversationDTO]) async throws -> Void
    var create: @Sendable (String?, Date, ConversationState) async throws -> UUID
    var createWithId: @Sendable (UUID, String?, Date, ConversationState) async throws -> Void
    var upsert: @Sendable (ConversationSnapshot) async throws -> Void
    var rename: @Sendable (UUID, String?) async throws -> ConversationSnapshot?
    var delete: @Sendable (UUID) async throws -> ConversationSnapshot?
    var markActivity: @Sendable (UUID, Date) async throws -> Void
    var updateState: @Sendable (UUID, ConversationState) async throws -> Void
    var setDeletionState: @Sendable (Bool, [UUID]) async throws -> Void
    var deletionState: @Sendable (UUID) async throws -> Bool?
    var snapshot: @Sendable (UUID) async throws -> ConversationSnapshot?
    var listOrderedByActivity: @Sendable () async throws -> [ConversationSnapshot]
}

struct StorageInstallableEdit: Equatable, Sendable {
    var capability: Capability
    var kind: ProviderKind
    var resourceID: String
    var localPath: URL
}

struct StorageInstallableDelete: Equatable, Sendable {
    var capability: Capability
    var kind: ProviderKind
    var resourceID: String
}

extension StorageClient {
    static func live(storage: Storage) -> Self {
        Self(
            selections: .live(storage: storage),
            providerInstances: .live(storage: storage),
            installables: .live(storage: storage),
            conversations: .live(storage: storage),
            tempHistory: .live(storage: storage)
        )
    }
}

private extension StorageSelectionClient {
    static func live(storage: Storage) -> Self {
        Self(
            apply: { write in
                let params: (any Encodable & Sendable)?
                switch write.params {
                case .none:
                    params = nil
                case let .llm(value):
                    params = value
                case let .ttsVoice(voiceParams):
                    params = voiceParams
                }
                storageSelectionLogger.info(
                    "selection_write_apply",
                    metadata: [
                        "capability": .string(write.capability.rawValue),
                        "instanceId": .string(write.instanceId.uuidString),
                        "resourceId": .string(write.resourceID ?? "nil"),
                        "providerKind": .string(write.providerKind.rawValue)
                    ]
                )

                await storage.applySelection(
                    capability: write.capability,
                    providerKind: write.providerKind,
                    instanceId: write.instanceId,
                    resourceID: write.resourceID,
                    params: params,
                    clearParams: write.clearParams
                )
            },
            snapshot: { capability in
                await storage.roleSelection.snapshot(capability: capability)
            },
            observe: { capability, replayCurrent in
                await storage.roleSelection.observe(capability: capability, replayCurrent: replayCurrent)
            }
        )
    }
}

extension StorageSelectionClient {
    static let noop = Self(
        apply: { _ in },
        snapshot: { _ in nil },
        observe: { _, _ in AsyncStream { $0.finish() } }
    )
}

private extension StorageProviderInstancesClient {
    static func live(storage: Storage) -> Self {
        Self(
            list: { capability in
                await storage.providerInstances.list(capability: capability)
            },
            edit: { edit in
                await storage.providerInstances.edit(
                    id: edit.id,
                    baseURL: edit.baseURL,
                    authKind: edit.authKind,
                    secret: edit.secret,
                    secretSynchronizable: edit.secretSynchronizable
                )
            },
            snapshot: { id in
                await storage.providerInstances.snapshot(id: id)
            },
            kind: { id in
                await storage.providerInstances.getKind(id: id)
            },
            observe: { capability, replayCurrent in
                await storage.providerInstances.observe(capability: capability, replayCurrent: replayCurrent)
            }
        )
    }
}

private extension StorageInstallablesClient {
    static func live(storage: Storage) -> Self {
        Self(
            edit: { edit in
                await storage.installables.edit(
                    capability: edit.capability,
                    kind: edit.kind,
                    resourceID: edit.resourceID,
                    localPath: edit.localPath
                )
            },
            delete: { delete in
                await storage.installables.delete(
                    capability: delete.capability,
                    kind: delete.kind,
                    resourceID: delete.resourceID
                )
            },
            localURL: { capability, kind, resourceID in
                await storage.installables.getLocalUrl(
                    cap: capability,
                    kind: kind,
                    resourceID: resourceID
                )
            },
            observe: { capability, replayCurrent in
                await storage.installables.observe(
                    capability: capability,
                    replayCurrent: replayCurrent
                )
            }
        )
    }
}

private extension StorageTempHistoryClient {
    static func live(storage: Storage) -> Self {
        Self(
            createConversation: { snapshot in
                try await storage.tempConversations.create(snapshot)
            },
            createMessage: { snapshot in
                try await storage.tempMessages.create(snapshot)
            },
            promoteConversation: { temp, durable in
                try await storage.conversations.promote(temp: temp, durable: durable)
            },
            promoteMessage: { temp, durable in
                try await storage.messageStore.promote(temp: temp, durable: durable)
            },
            hasPendingMessages: { id in
                try await storage.tempMessages.hasPendingMessages(conversationId: id)
            },
            pendingMessages: { id in
                try await storage.tempMessages.pendingMessages(conversationId: id)
            },
            markMessagesAcknowledged: { ids in
                try await storage.tempMessages.markAcknowledged(ids)
            },
            deleteConversation: { id in
                try await storage.tempConversations.delete(id)
            },
            deleteMessage: { id in
                try await storage.tempMessages.delete(id)
            }
        )
    }
}

private extension StorageConversationsClient {
    static func live(storage: Storage) -> Self {
        Self(
            importConversation: { dto in try await storage.conversations.importConversation(dto) },
            importConversations: { dtos in try await storage.conversations.importConversations(dtos) },
            create: { title, createdAt, state in
                try await storage.conversations.create(title: title, createdAt: createdAt, state: state)
            },
            createWithId: { id, title, createdAt, state in
                try await storage.conversations.create(id: id, title: title, createdAt: createdAt, state: state)
            },
            upsert: { snapshot in try await storage.conversations.upsert(snapshot) },
            rename: { id, title in try await storage.conversations.rename(id, title: title) },
            delete: { id in try await storage.conversations.delete(id) },
            markActivity: { id, date in try await storage.conversations.markActivity(conversationId: id, at: date) },
            updateState: { id, state in try await storage.conversations.updateState(conversationId: id, state: state) },
            setDeletionState: { isDeleted, ids in try await storage.conversations.setDeletionState(isDeleted, for: ids) },
            deletionState: { id in try await storage.conversations.deletionState(for: id) },
            snapshot: { id in try await storage.conversations.snapshot(id) },
            listOrderedByActivity: {
                let durable = try await storage.conversations.listOrderedByActivity()
                let temps = try await storage.tempConversations.listOrderedByActivity()
                return Self.mergeConversations(durable: durable, temps: temps)
            }
        )
    }

    static func mergeConversations(
        durable: [ConversationSnapshot],
        temps: [TempConversationSnapshot]
    ) -> [ConversationSnapshot] {
        var merged: [UUID: ConversationSnapshot] = [:]
        merged.reserveCapacity(durable.count + temps.count)

        func merge(_ snapshot: ConversationSnapshot) {
            guard let existing = merged[snapshot.id] else {
                merged[snapshot.id] = snapshot
                return
            }

            if snapshot.lastActivityAt > existing.lastActivityAt {
                merged[snapshot.id] = snapshot
                return
            }

            if snapshot.lastActivityAt < existing.lastActivityAt {
                return
            }

            if snapshot.createdAt > existing.createdAt {
                merged[snapshot.id] = snapshot
                return
            }

            if snapshot.createdAt < existing.createdAt {
                return
            }

            if existing.isDeleted, snapshot.isDeleted == false {
                merged[snapshot.id] = snapshot
            }
        }

        for snapshot in durable {
            merge(snapshot)
        }

        for temp in temps {
            merge(temp.toConversationSnapshot())
        }

        var combined = Array(merged.values)
        combined.sort { lhs, rhs in
            if lhs.lastActivityAt != rhs.lastActivityAt {
                return lhs.lastActivityAt > rhs.lastActivityAt
            }

            if lhs.createdAt != rhs.createdAt {
                return lhs.createdAt > rhs.createdAt
            }

            return lhs.id.uuidString.lowercased() < rhs.id.uuidString.lowercased()
        }

        return combined
    }
}

extension StorageClient {
    static var unimplemented: Self {
        Self(
            selections: .unimplemented,
            providerInstances: .unimplemented,
            installables: .unimplemented,
            conversations: .unimplemented,
            tempHistory: .unimplemented
        )
    }
}

extension StorageSelectionClient {
    static var unimplemented: Self {
        Self(
            apply: { _ in XCTFail("StorageSelectionClient.apply is unimplemented") },
            snapshot: { capability in
                XCTFail("StorageSelectionClient.snapshot(\(capability)) is unimplemented")
                return nil
            },
            observe: { capability, _ in
                XCTFail("StorageSelectionClient.observe(\(capability)) is unimplemented")
                return AsyncStream { continuation in continuation.finish() }
            }
        )
    }
}

extension StorageProviderInstancesClient {
    static var unimplemented: Self {
        Self(
            list: { _ in
                XCTFail("StorageProviderInstancesClient.list is unimplemented")
                return []
            },
            edit: { _ in
                XCTFail("StorageProviderInstancesClient.edit is unimplemented")
                return nil
            },
            snapshot: { _ in
                XCTFail("StorageProviderInstancesClient.snapshot is unimplemented")
                return nil
            },
            kind: { _ in
                XCTFail("StorageProviderInstancesClient.kind is unimplemented")
                return nil
            },
            observe: { capability, _ in
                XCTFail("StorageProviderInstancesClient.observe(\(capability)) is unimplemented")
                return AsyncStream { continuation in continuation.finish() }
            }
        )
    }

    static var noop: Self {
        Self(
            list: { _ in [] },
            edit: { _ in nil },
            snapshot: { _ in nil },
            kind: { _ in nil },
            observe: { _, _ in AsyncStream { $0.finish() } }
        )
    }
}

extension StorageInstallablesClient {
    static var unimplemented: Self {
        Self(
            edit: { _ in XCTFail("StorageInstallablesClient.edit is unimplemented") },
            delete: { _ in
                XCTFail("StorageInstallablesClient.delete is unimplemented")
                return false
            },
            localURL: { _, _, _ in
                XCTFail("StorageInstallablesClient.localURL is unimplemented")
                return nil
            },
            observe: { capability, _ in
                XCTFail("StorageInstallablesClient.observe(\(capability)) is unimplemented")
                return AsyncStream { $0.finish() }
            }
        )
    }

    static var noop: Self {
        Self(
            edit: { _ in },
            delete: { _ in false },
            localURL: { _, _, _ in nil },
            observe: { _, _ in AsyncStream { $0.finish() } }
        )
    }
}

extension StorageTempHistoryClient {
    static var unimplemented: Self {
        Self(
            createConversation: XCTestDynamicOverlay.unimplemented("StorageTempHistoryClient.createConversation"),
            createMessage: XCTestDynamicOverlay.unimplemented("StorageTempHistoryClient.createMessage"),
            promoteConversation: XCTestDynamicOverlay.unimplemented("StorageTempHistoryClient.promoteConversation"),
            promoteMessage: { _, _ in
                XCTFail("StorageTempHistoryClient.promoteMessage is unimplemented")
                return MessagePromotionResult(
                    promotedMessageIDs: [],
                    cursor: MessagePromotionCursor(),
                    didAdvanceCursor: false
                )
            },
            hasPendingMessages: { _ in
                XCTFail("StorageTempHistoryClient.hasPendingMessages is unimplemented")
                return false
            },
            pendingMessages: { _ in
                XCTFail("StorageTempHistoryClient.pendingMessages is unimplemented")
                return []
            },
            markMessagesAcknowledged: { _ in
                XCTFail("StorageTempHistoryClient.markMessagesAcknowledged is unimplemented")
            },
            deleteConversation: XCTestDynamicOverlay.unimplemented("StorageTempHistoryClient.deleteConversation"),
            deleteMessage: XCTestDynamicOverlay.unimplemented("StorageTempHistoryClient.deleteMessage")
        )
    }

    static var testValue: Self {
        Self(
            createConversation: { _ in },
            createMessage: { _ in },
            promoteConversation: { _, _ in },
            promoteMessage: { _, _ in
                MessagePromotionResult(
                    promotedMessageIDs: [],
                    cursor: MessagePromotionCursor(),
                    didAdvanceCursor: false
                )
            },
            hasPendingMessages: { _ in false },
            pendingMessages: { _ in [] },
            markMessagesAcknowledged: { _ in },
            deleteConversation: { _ in },
            deleteMessage: { _ in }
        )
    }
}

extension StorageConversationsClient {
    static var unimplemented: Self {
        Self(
            importConversation: XCTestDynamicOverlay.unimplemented("StorageConversationsClient.importConversation"),
            importConversations: XCTestDynamicOverlay.unimplemented("StorageConversationsClient.importConversations"),
            create: { _, _, _ in
                XCTFail("StorageConversationsClient.create is unimplemented")
                return UUID()
            },
            createWithId: XCTestDynamicOverlay.unimplemented("StorageConversationsClient.createWithId"),
            upsert: XCTestDynamicOverlay.unimplemented("StorageConversationsClient.upsert"),
            rename: { _, _ in
                XCTFail("StorageConversationsClient.rename is unimplemented")
                return nil
            },
            delete: { _ in
                XCTFail("StorageConversationsClient.delete is unimplemented")
                return nil
            },
            markActivity: XCTestDynamicOverlay.unimplemented("StorageConversationsClient.markActivity"),
            updateState: XCTestDynamicOverlay.unimplemented("StorageConversationsClient.updateState"),
            setDeletionState: XCTestDynamicOverlay.unimplemented("StorageConversationsClient.setDeletionState"),
            deletionState: { _ in
                XCTFail("StorageConversationsClient.deletionState is unimplemented")
                return nil
            },
            snapshot: { _ in
                XCTFail("StorageConversationsClient.snapshot is unimplemented")
                return nil
            },
            listOrderedByActivity: {
                XCTFail("StorageConversationsClient.listOrderedByActivity is unimplemented")
                return []
            }
        )
    }
}

// MARK: - Global namespace for factories (avoids scattered static inits)
enum AppClients {
    enum StorageDependency {
        /// Live factory re-exposed via a stable global namespace
        static func live(_ storage: Storage) -> StorageClient {
            StorageClient.live(storage: storage)
        }
        /// Unimplemented factory (computed, so no static-init order issues)
        static var unimplemented: StorageClient {
            StorageClient.unimplemented
        }
    }
}

private enum StorageClientKey: DependencyKey {
    static var liveValue: StorageClient { .unimplemented }
    static var testValue: StorageClient { .unimplemented }
}

private enum StorageTempHistoryClientKey: DependencyKey {
    static var liveValue: StorageTempHistoryClient { .unimplemented }
    static var testValue: StorageTempHistoryClient { .testValue }
    static var previewValue: StorageTempHistoryClient { .testValue }
}

extension DependencyValues {
    var storageClient: StorageClient {
        get { self[StorageClientKey.self] }
        set { self[StorageClientKey.self] = newValue }
    }

    var tempHistory: StorageTempHistoryClient {
        get { self[StorageTempHistoryClientKey.self] }
        set { self[StorageTempHistoryClientKey.self] = newValue }
    }
}
