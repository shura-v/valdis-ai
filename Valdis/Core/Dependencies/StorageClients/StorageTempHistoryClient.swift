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
    var createConversation: @Sendable (TempConversationSnapshot) async throws -> Void
    var createMessage: @Sendable (TempMessageSnapshot) async throws -> Void
    var promoteConversation: @Sendable (TempConversationSnapshot, ConversationSnapshot) async throws -> Void
    var promoteMessage: @Sendable (TempMessageSnapshot, MessageSnapshot) async throws -> MessagePromotionResult
    var hasPendingMessages: @Sendable (UUID) async throws -> Bool
    var pendingMessages: @Sendable (UUID) async throws -> [TempMessageSnapshot]
    var markMessagesAcknowledged: @Sendable ([UUID]) async throws -> Void
    var deleteConversation: @Sendable (UUID) async throws -> Void
    var deleteMessage: @Sendable (UUID) async throws -> Void
    var conversationSnapshot: @Sendable (UUID) async throws -> TempConversationSnapshot?
}

extension StorageTempHistoryClient {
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
            },
            conversationSnapshot: { id in
                try await storage.tempConversations.snapshot(id)
            }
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
            deleteMessage: XCTestDynamicOverlay.unimplemented("StorageTempHistoryClient.deleteMessage"),
            conversationSnapshot: XCTestDynamicOverlay.unimplemented("StorageTempHistoryClient.conversationSnapshot")
        )
    }
}
