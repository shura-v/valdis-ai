//
//  MessagesClient.swift
//  Valdis
//
//  Created by ChatGPT on 2025-11-21.
//

import ComposableArchitecture
import Foundation
import XCTestDynamicOverlay

struct MessagesClient: Sendable {
    var importMessage: @Sendable (_ dto: MessageDTO) async throws -> Void
    var importMessages: @Sendable (_ dtos: [MessageDTO]) async throws -> Void
    var upsert: @Sendable (_ snapshot: MessageSnapshot) async throws -> Void
    var orderedMessages: @Sendable (_ conversationId: UUID) async throws -> [MessageSnapshot]
    var latestMessages: @Sendable (_ conversationId: UUID, _ limit: Int) async throws -> [MessageSnapshot]
    var highestAcknowledgedSequence: @Sendable (
        _ conversationId: UUID,
        _ excluding: Set<UUID>
    ) async throws -> Int?
    var deleteConversation: @Sendable (_ conversationId: UUID) async throws -> Void
    var delete: @Sendable (_ id: UUID) async throws -> Void
}

extension MessagesClient {
    static let unimplemented = Self(
        importMessage: { _ in
            XCTFail("MessagesClient.importMessage is unimplemented")
        },
        importMessages: { _ in
            XCTFail("MessagesClient.importMessages is unimplemented")
        },
        upsert: { _ in
            XCTFail("MessagesClient.upsert is unimplemented")
        },
        orderedMessages: { _ in
            XCTFail("MessagesClient.orderedMessages is unimplemented")
            return []
        },
        latestMessages: { _, _ in
            XCTFail("MessagesClient.latestMessages is unimplemented")
            return []
        },
        highestAcknowledgedSequence: { _, _ in
            XCTFail("MessagesClient.highestAcknowledgedSequence is unimplemented")
            return nil
        },
        deleteConversation: { _ in
            XCTFail("MessagesClient.deleteConversation is unimplemented")
        },
        delete: { _ in
            XCTFail("MessagesClient.delete is unimplemented")
        }
    )
}

extension MessagesClient {
    static let testValue = Self(
        importMessage: { _ in },
        importMessages: { _ in },
        upsert: { _ in },
        orderedMessages: { _ in [] },
        latestMessages: { _, _ in [] },
        highestAcknowledgedSequence: { _, _ in nil },
        deleteConversation: { _ in },
        delete: { _ in }
    )
}

extension MessagesClient {
    static func live(repo: MessageRepo) -> Self {
        Self(
            importMessage: { dto in try await repo.importMessage(dto) },
            importMessages: { dtos in try await repo.importMessages(dtos) },
            upsert: { snapshot in try await repo.upsert(snapshot) },
            orderedMessages: { conversationId in try await repo.orderedMessages(conversationId: conversationId) },
            latestMessages: { conversationId, limit in try await repo.latestMessages(conversationId: conversationId, limit: limit) },
            highestAcknowledgedSequence: { conversationId, excluding in
                try await repo.highestAcknowledgedSequence(conversationId: conversationId, excluding: excluding)
            },
            deleteConversation: { conversationId in try await repo.deleteConversation(conversationId) },
            delete: { id in try await repo.delete(id) }
        )
    }
}

private enum MessagesClientKey: DependencyKey {
    static let liveValue = MessagesClient.unimplemented
    static let testValue = MessagesClient.testValue
}

extension DependencyValues {
    var messages: MessagesClient {
        get { self[MessagesClientKey.self] }
        set { self[MessagesClientKey.self] = newValue }
    }
}
