//
//  StorageTempHistoryClient.swift
//  Valdis
//
//  Created by ChatGPT on 2025-10-30.
//

import ComposableArchitecture
import Foundation
import XCTestDynamicOverlay

struct StorageTempHistoryClient: Sendable {
    var createMessage: @Sendable (TempMessageSnapshot) async throws -> Void
    var promoteMessage: @Sendable (TempMessageSnapshot, MessageSnapshot) async throws -> MessagePromotionResult
    var hasPendingMessages: @Sendable (UUID) async throws -> Bool
    var pendingMessages: @Sendable (UUID) async throws -> [TempMessageSnapshot]
    var markMessagesAcknowledged: @Sendable ([UUID]) async throws -> Void
    var deleteMessage: @Sendable (UUID) async throws -> Void
}

extension StorageTempHistoryClient {
    static func live(storage: Storage) -> Self {
        Self(
            createMessage: { snapshot in
                try await storage.tempMessages.create(snapshot)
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
            deleteMessage: { id in
                try await storage.tempMessages.delete(id)
            }
        )
    }
}

extension StorageTempHistoryClient {
    static var unimplemented: Self {
        Self(
            createMessage: XCTestDynamicOverlay.unimplemented("StorageTempHistoryClient.createMessage"),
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
            deleteMessage: XCTestDynamicOverlay.unimplemented("StorageTempHistoryClient.deleteMessage")
        )
    }
}
