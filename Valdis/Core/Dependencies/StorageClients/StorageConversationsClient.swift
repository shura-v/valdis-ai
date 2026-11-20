//
//  StorageConversationsClient.swift
//  Valdis
//
//  Created by ChatGPT on 2025-10-30.
//

import ComposableArchitecture
import Foundation
import XCTestDynamicOverlay

struct StorageConversationsClient: Sendable {
    var importConversation: @Sendable (_ dto: ConversationDTO, _ stateOnly: Bool) async throws -> Void
    var importConversations: @Sendable ([ConversationDTO]) async throws -> Void
    var create: @Sendable (String?, Date, ConversationState) async throws -> UUID
    var createWithId: @Sendable (UUID, String?, Date, ConversationState) async throws -> Void
    var upsert: @Sendable (ConversationSnapshot) async throws -> Void
    var rename: @Sendable (UUID, String?) async throws -> ConversationSnapshot?
    var delete: @Sendable (UUID) async throws -> ConversationSnapshot?
    var markActivity: @Sendable (UUID, Date) async throws -> Void
    var updateState: @Sendable (UUID, ConversationState, String?, AppErrorCode?) async throws -> Void
    var setDeletionState: @Sendable (Bool, [UUID]) async throws -> Void
    var deletionState: @Sendable (UUID) async throws -> Bool?
    var snapshot: @Sendable (UUID) async throws -> ConversationSnapshot?
    var listOrderedByActivity: @Sendable () async throws -> [ConversationSnapshot]
    var observe: @Sendable (UUID, Bool) async -> AsyncStream<ConversationSnapshot?> =
        { _, _ in AsyncStream { continuation in continuation.finish() } }
}

extension StorageConversationsClient {
    static func live(storage: Storage) -> Self {
        Self(
            importConversation: { dto, stateOnly in try await storage.conversations.importConversation(dto, stateOnly: stateOnly) },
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
            updateState: { id, state, lastError, lastAppErrorCode in
                try await storage.conversations.updateState(
                    conversationId: id,
                    state: state,
                    lastErrorMessage: lastError,
                    lastAppErrorCode: lastAppErrorCode
                )
            },
            setDeletionState: { isDeleted, ids in try await storage.conversations.setDeletionState(isDeleted, for: ids) },
            deletionState: { id in try await storage.conversations.deletionState(for: id) },
            snapshot: { id in try await storage.conversations.snapshot(id) },
            listOrderedByActivity: {
                try await storage.conversations.listOrderedByActivity()
            },
            observe: { id, replayCurrent in
                await storage.conversations.observe(id: id, replayCurrent: replayCurrent)
            }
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
            },
            observe: { _, _ in
                XCTFail("StorageConversationsClient.observe is unimplemented")
                return AsyncStream { continuation in
                    continuation.finish()
                }
            }
        )
    }
}
