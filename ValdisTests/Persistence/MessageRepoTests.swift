import Foundation
import XCTest
@testable import Valdis

@MainActor
final class MessageRepoTests: XCTestCase {
    func testImportPreservesSequenceFlags() async throws {
        let storage = try Storage.makeInMemoryTestStorage()
        let conversationID = UUID()
        let now = Date()

        try await storage.conversations.create(
            id: conversationID,
            title: nil,
            createdAt: now,
            state: .idle
        )

        let userID = UUID()
        let userSnapshot = MessageSnapshot(
            id: userID,
            conversationId: conversationID,
            seq: 0,
            isDeleted: false,
            role: .user,
            text: "Hello",
            createdAt: now,
            updatedAt: now
        )

        try await storage.messages.upsert(userSnapshot)

        let assistantID = UUID()
        let assistantDTO = MessageDTO(
            id: assistantID,
            conversation_id: conversationID,
            seq: 1,
            role: .assistant,
            text: "Hi there",
            created_at: now.addingTimeInterval(1),
            updated_at: now.addingTimeInterval(1)
        )

        try await storage.messages.importMessages([assistantDTO])

        let snapshots = try await storage.messages.orderedMessages(conversationId: conversationID)
        XCTAssertEqual(snapshots.count, 2)
        XCTAssertEqual(snapshots.map(\.role), [.user, .assistant])
        XCTAssertEqual(snapshots.map(\.seq), [0, 1])
        XCTAssertEqual(snapshots.last?.id, assistantID)
    }

    func testOrderingUsesUpdatedAtWhenSequenceFlagsMatch() async throws {
        let storage = try Storage.makeInMemoryTestStorage()
        let conversationID = UUID()
        let now = Date()

        try await storage.conversations.create(
            id: conversationID,
            title: nil,
            createdAt: now,
            state: .idle
        )

        let userSnapshot = MessageSnapshot(
            id: UUID(),
            conversationId: conversationID,
            seq: 0,
            isDeleted: false,
            role: .user,
            text: "First",
            createdAt: now,
            updatedAt: now
        )

        try await storage.messages.upsert(userSnapshot)

        let firstAssistantId = UUID()
        let firstAssistant = MessageDTO(
            id: firstAssistantId,
            conversation_id: conversationID,
            seq: 1,
            role: .assistant,
            text: "Response",
            created_at: now.addingTimeInterval(1),
            updated_at: now.addingTimeInterval(10)
        )
        try await storage.messages.importMessages([firstAssistant])

        let followupID = UUID()
        let followup = MessageDTO(
            id: followupID,
            conversation_id: conversationID,
            seq: 1,
            role: .assistant,
            text: "Follow-up",
            created_at: now.addingTimeInterval(2),
            updated_at: now.addingTimeInterval(5)
        )
        try await storage.messages.importMessages([followup])

        let snapshots = try await storage.messages.orderedMessages(conversationId: conversationID)
        XCTAssertEqual(snapshots.count, 3)
        XCTAssertEqual(snapshots.map(\.role), [.user, .assistant, .assistant])
        XCTAssertEqual(snapshots.map(\.seq), [0, 1, 1])
        XCTAssertEqual(snapshots.first?.text, "First")
        XCTAssertEqual(snapshots[1].id, firstAssistantId)
        XCTAssertEqual(snapshots.last?.id, followupID)
    }
}
