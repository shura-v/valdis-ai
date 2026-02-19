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
    var snapshot: @Sendable (_ id: UUID) async throws -> MessageSnapshot?
    var updateText: @Sendable (_ id: UUID, _ text: String, _ updatedAt: Date) async throws -> MessageSnapshot?
    var markDeletedAfter: @Sendable (_ reference: MessageSnapshot, _ updatedAt: Date) async throws -> [MessageSnapshot]
    var orderedMessages: @Sendable (_ conversationId: UUID, _ tailLimit: Int?, _ includeLatestSummary: Bool) async throws -> [MessageSnapshot]
    var historySnapshots: @Sendable (_ conversationId: UUID) async throws -> [MessageSnapshot]
    var latestMessages: @Sendable (_ conversationId: UUID, _ limit: Int) async throws -> [MessageSnapshot]
    var deleteConversation: @Sendable (_ conversationId: UUID) async throws -> Void
    var delete: @Sendable (_ id: UUID) async throws -> Void
    var softDelete: @Sendable (_ id: UUID, _ updatedAt: Date) async throws -> Void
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
        snapshot: { _ in
            XCTFail("MessagesClient.snapshot is unimplemented")
            return nil
        },
        updateText: { _, _, _ in
            XCTFail("MessagesClient.updateText is unimplemented")
            return nil
        },
        markDeletedAfter: { _, _ in
            XCTFail("MessagesClient.markDeletedAfter is unimplemented")
            return []
        },
        orderedMessages: { _, _, _ in
            XCTFail("MessagesClient.orderedMessages is unimplemented")
            return []
        },
        historySnapshots: { _ in
            XCTFail("MessagesClient.historySnapshots is unimplemented")
            return []
        },
        latestMessages: { _, _ in
            XCTFail("MessagesClient.latestMessages is unimplemented")
            return []
        },
        deleteConversation: { _ in
            XCTFail("MessagesClient.deleteConversation is unimplemented")
        },
        delete: { _ in
            XCTFail("MessagesClient.delete is unimplemented")
        },
        softDelete: { _, _ in
            XCTFail("MessagesClient.softDelete is unimplemented")
        }
    )
}

extension MessagesClient {
    static let testValue = Self(
        importMessage: { _ in },
        importMessages: { _ in },
        upsert: { _ in },
        snapshot: { _ in nil },
        updateText: { _, _, _ in nil },
        markDeletedAfter: { _, _ in [] },
        orderedMessages: { _, _, _ in [] },
        historySnapshots: { _ in [] },
        latestMessages: { _, _ in [] },
        deleteConversation: { _ in },
        delete: { _ in },
        softDelete: { _, _ in }
    )
}

extension MessagesClient {
    static func live(repo: MessageRepo) -> Self {
        Self(
            importMessage: { dto in try await repo.importMessage(dto) },
            importMessages: { dtos in try await repo.importMessages(dtos) },
            upsert: { snapshot in try await repo.upsert(snapshot) },
            snapshot: { id in try await repo.snapshot(id) },
            updateText: { id, text, updatedAt in
                try await repo.updateText(id, text: text, updatedAt: updatedAt)
            },
            markDeletedAfter: { reference, updatedAt in
                try await repo.markDeletedAfter(reference: reference, updatedAt: updatedAt)
            },
            orderedMessages: { conversationId, tailLimit, includeLatestSummary in
                try await repo.orderedMessages(
                    conversationId: conversationId,
                    tailLimit: tailLimit,
                    includeLatestSummary: includeLatestSummary
                )
            },
            historySnapshots: { conversationId in
                try await repo.historySnapshots(conversationId: conversationId)
            },
            latestMessages: { conversationId, limit in try await repo.latestMessages(conversationId: conversationId, limit: limit) },
            deleteConversation: { conversationId in try await repo.deleteConversation(conversationId) },
            delete: { id in try await repo.delete(id) },
            softDelete: { id, updatedAt in try await repo.softDelete(id, updatedAt: updatedAt) }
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
