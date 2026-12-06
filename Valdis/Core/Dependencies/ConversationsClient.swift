//
//  ConversationsClient.swift
//  Valdis
//
//  Created by ChatGPT on 2025-11-21.
//

import ComposableArchitecture
import Foundation
import IssueReporting

struct ConversationsClient: Sendable {
    var importConversation: @Sendable (_ dto: ConversationDTO, _ stateOnly: Bool) async throws -> Void
    var importConversations: @Sendable (_ dtos: [ConversationDTO]) async throws -> Void
    var create: @Sendable (
        _ title: String?,
        _ createdAt: Date,
        _ state: ConversationState
    ) async throws -> UUID
    var createWithId: @Sendable (
        _ id: UUID,
        _ title: String?,
        _ createdAt: Date,
        _ state: ConversationState
    ) async throws -> Void
    var upsert: @Sendable (_ conversation: Conversation) async throws -> Void
    var rename: @Sendable (_ id: UUID, _ title: String?) async throws -> ConversationSnapshot?
    var delete: @Sendable (_ id: UUID) async throws -> ConversationSnapshot?
    var markActivity: @Sendable (_ conversationId: UUID, _ date: Date) async throws -> Void
    var updateState: @Sendable (
        _ conversationId: UUID,
        _ state: ConversationState,
        _ lastErrorMessage: String?,
        _ lastAppErrorCode: AppErrorCode?
    ) async throws -> Void
    var setDeletionState: @Sendable (_ isDeleted: Bool, _ ids: [UUID]) async throws -> Void
    var deletionState: @Sendable (_ id: UUID) async throws -> Bool?
    var snapshot: @Sendable (_ id: UUID) async throws -> ConversationSnapshot?
    var listOrderedByActivity: @Sendable () async throws -> [ConversationSnapshot]
    var observe: @Sendable (_ id: UUID, _ replayCurrent: Bool) async -> AsyncStream<ConversationSnapshot?> =
        { _, _ in AsyncStream { continuation in continuation.finish() } }
}

extension ConversationsClient {
    static let unimplemented = Self(
        importConversation: { _, _ in
            reportIssue("ConversationsClient.importConversation is unimplemented")
        },
        importConversations: { _ in
            reportIssue("ConversationsClient.importConversations is unimplemented")
        },
        create: { _, _, _ in
            reportIssue("ConversationsClient.create is unimplemented")
            return UUID()
        },
        createWithId: { _, _, _, _ in
            reportIssue("ConversationsClient.createWithId is unimplemented")
        },
        upsert: { _ in
            reportIssue("ConversationsClient.upsert is unimplemented")
        },
        rename: { _, _ in
            reportIssue("ConversationsClient.rename is unimplemented")
            return nil
        },
        delete: { _ in
            reportIssue("ConversationsClient.delete is unimplemented")
            return nil
        },
        markActivity: { _, _ in
            reportIssue("ConversationsClient.markActivity is unimplemented")
        },
        updateState: { _, _, _, _ in
            reportIssue("ConversationsClient.updateState is unimplemented")
        },
        setDeletionState: { _, _ in
            reportIssue("ConversationsClient.setDeletionState is unimplemented")
        },
        deletionState: { _ in
            reportIssue("ConversationsClient.deletionState is unimplemented")
            return nil
        },
        snapshot: { _ in
            reportIssue("ConversationsClient.snapshot is unimplemented")
            return nil
        },
        listOrderedByActivity: {
            reportIssue("ConversationsClient.listOrderedByActivity is unimplemented")
            return []
        },
        observe: { _, _ in
            reportIssue("ConversationsClient.observe is unimplemented")
            return AsyncStream { continuation in
                continuation.finish()
            }
        }
    )
}

extension ConversationsClient {
    static func live(storageClient: StorageClient) -> Self {
        let client = storageClient.conversations
        return Self(
            importConversation: client.importConversation,
            importConversations: { dtos in try await client.importConversations(dtos) },
            create: { title, createdAt, state in
                try await client.create(title, createdAt, state)
            },
            createWithId: { id, title, createdAt, state in
                try await client.createWithId(id, title, createdAt, state)
            },
            upsert: { conversation in try await client.upsert(conversation.toSnapshot()) },
            rename: { id, title in try await client.rename(id, title) },
            delete: { id in try await client.delete(id) },
            markActivity: { id, date in try await client.markActivity(id, date) },
            updateState: { id, state, lastError, lastAppErrorCode in
                try await client.updateState(id, state, lastError, lastAppErrorCode)
            },
            setDeletionState: { isDeleted, ids in try await client.setDeletionState(isDeleted, ids) },
            deletionState: { id in try await client.deletionState(id) },
            snapshot: { id in try await client.snapshot(id) },
            listOrderedByActivity: { try await client.listOrderedByActivity() },
            observe: { id, replayCurrent in await client.observe(id, replayCurrent) }
        )
    }
}

extension ConversationsClient {
    static let testValue = Self(
        importConversation: { _, _ in },
        importConversations: { _ in },
        create: { _, _, _ in UUID() },
        createWithId: { _, _, _, _ in },
        upsert: { _ in },
        rename: { _, _ in nil },
        delete: { _ in nil },
        markActivity: { _, _ in },
        updateState: { _, _, _, _ in },
        setDeletionState: { _, _ in },
        deletionState: { _ in nil },
        snapshot: { _ in nil },
        listOrderedByActivity: { [] },
        observe: { _, _ in AsyncStream { continuation in continuation.finish() } }
    )
}

private enum ConversationsClientKey: DependencyKey {
    static let liveValue = ConversationsClient.unimplemented
    static let testValue = ConversationsClient.testValue
}

extension DependencyValues {
    var conversations: ConversationsClient {
        get { self[ConversationsClientKey.self] }
        set { self[ConversationsClientKey.self] = newValue }
    }
}
