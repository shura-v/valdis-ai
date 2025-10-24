import XCTest
import SwiftData
@testable import Valdis

@discardableResult
func XCTAssertThrowsErrorAsync<T>(
    _ expression: @autoclosure () async throws -> T,
    _ message: @autoclosure () -> String = "",
    file: StaticString = #filePath,
    line: UInt = #line,
    _ errorHandler: (Error) -> Void = { _ in }
) async {
    do {
        _ = try await expression()
        XCTFail(message(), file: file, line: line)
    } catch {
        errorHandler(error)
    }
}

final class TempStoragePromotionTests: XCTestCase {
    private func makeStorage() throws -> Storage {
        let schema = Schema([
            Conversation.self,
            Message.self,
            ProviderInstance.self,
            RoleSelection.self,
            LastInstance.self,
            LastResource.self,
            InstallableResource.self,
            TempConversation.self,
            TempMessage.self
        ])
        let container = try ModelContainer(for: schema)
        return Storage(container: container)
    }

    func testPromoteConversationPreservesIdentifier() async throws {
        let storage = try makeStorage()
        let client = WorkflowStorageClient.live(storage: storage)

        let conversationId = UUID()
        let createdAt = Date()
        let temp = TempConversationSnapshot(
            id: conversationId,
            title: "Temp",
            createdAt: createdAt,
            lastActivityAt: createdAt,
            state: .sending
        )
        try await client.tempHistory.createConversation(temp)

        let durable = ConversationSnapshot(
            id: conversationId,
            title: "Durable",
            createdAt: createdAt,
            lastActivityAt: createdAt,
            state: .streaming,
            isDeleted: false
        )

        try await client.tempHistory.promoteConversation(temp, durable)

        let context = ModelContext(storage.modelContainer)
        let fetch = FetchDescriptor<Conversation>(predicate: #Predicate { $0.id == conversationId })
        let durableRecords = try context.fetch(fetch)
        XCTAssertEqual(durableRecords.count, 1)
        XCTAssertEqual(durableRecords.first?.id, conversationId)

        let tempFetch = FetchDescriptor<TempConversation>(predicate: #Predicate { $0.id == conversationId })
        XCTAssertTrue(try context.fetch(tempFetch).isEmpty)
    }

    func testPromoteConversationIdentifierMismatch() async throws {
        let storage = try makeStorage()
        let client = WorkflowStorageClient.live(storage: storage)

        let temp = TempConversationSnapshot(
            id: UUID(),
            title: nil,
            createdAt: Date(),
            lastActivityAt: Date(),
            state: .idle
        )
        let durable = ConversationSnapshot(
            id: UUID(),
            title: nil,
            createdAt: Date(),
            lastActivityAt: Date(),
            state: .idle,
            isDeleted: false
        )

        await XCTAssertThrowsErrorAsync(
            try await client.tempHistory.promoteConversation(temp, durable)
        ) { error in
            guard case let TempPromotionError.identifierMismatch(expected, actual) = error else {
                return XCTFail("Unexpected error: \(error)")
            }
            XCTAssertEqual(expected, temp.id)
            XCTAssertEqual(actual, durable.id)
        }
    }

    func testPromoteMessagePreservesIdentifier() async throws {
        let storage = try makeStorage()
        let client = WorkflowStorageClient.live(storage: storage)

        let conversationId = UUID()
        let messageId = UUID()
        let createdAt = Date()
        let tempMessage = TempMessageSnapshot(
            id: messageId,
            conversationId: conversationId,
            role: .user,
            text: "Hello",
            createdAt: createdAt,
            updatedAt: createdAt
        )
        try await client.tempHistory.createMessage(tempMessage)

        let durableMessage = MessageSnapshot(
            id: messageId,
            conversationId: conversationId,
            seq: 1,
            isDeleted: false,
            role: .assistant,
            text: "Hi",
            createdAt: createdAt,
            updatedAt: createdAt
        )
        try await client.tempHistory.promoteMessage(tempMessage, durableMessage)

        let context = ModelContext(storage.modelContainer)
        let fetch = FetchDescriptor<Message>(predicate: #Predicate { $0.id == messageId })
        let durableRecords = try context.fetch(fetch)
        XCTAssertEqual(durableRecords.count, 1)
        XCTAssertEqual(durableRecords.first?.id, messageId)

        let tempFetch = FetchDescriptor<TempMessage>(predicate: #Predicate { $0.id == messageId })
        XCTAssertTrue(try context.fetch(tempFetch).isEmpty)
    }

    func testPromoteMessageIdentifierMismatch() async throws {
        let storage = try makeStorage()
        let client = WorkflowStorageClient.live(storage: storage)

        let temp = TempMessageSnapshot(
            id: UUID(),
            conversationId: UUID(),
            role: .user,
            text: "temp",
            createdAt: Date(),
            updatedAt: Date()
        )
        let durable = MessageSnapshot(
            id: UUID(),
            conversationId: UUID(),
            seq: 1,
            isDeleted: false,
            role: .assistant,
            text: "durable",
            createdAt: Date(),
            updatedAt: Date()
        )

        await XCTAssertThrowsErrorAsync(
            try await client.tempHistory.promoteMessage(temp, durable)
        ) { error in
            guard case let TempPromotionError.identifierMismatch(expected, actual) = error else {
                return XCTFail("Unexpected error: \(error)")
            }
            XCTAssertEqual(expected, temp.id)
            XCTAssertEqual(actual, durable.id)
        }
    }

    func testPromoteConversationDeletesTempAfterDurableWrite() async throws {
        let storage = try makeStorage()
        let client = WorkflowStorageClient.live(storage: storage)

        let conversationId = UUID()
        let createdAt = Date()
        let durableSnapshot = ConversationSnapshot(
            id: conversationId,
            title: "Durable",
            createdAt: createdAt,
            lastActivityAt: createdAt,
            state: .idle,
            isDeleted: false
        )

        try await storage.conversations.upsert(durableSnapshot)

        let tempSnapshot = TempConversationSnapshot(
            id: conversationId,
            title: "Temp",
            createdAt: createdAt,
            lastActivityAt: createdAt,
            state: .idle
        )

        try await client.tempHistory.createConversation(tempSnapshot)
        try await client.tempHistory.promoteConversation(tempSnapshot, durableSnapshot)

        let context = ModelContext(storage.modelContainer)
        let tempFetch = FetchDescriptor<TempConversation>(predicate: #Predicate { $0.id == conversationId })
        XCTAssertTrue(try context.fetch(tempFetch).isEmpty)
    }

    func testPromoteMessageDeletesTempAfterDurableWrite() async throws {
        let storage = try makeStorage()
        let client = WorkflowStorageClient.live(storage: storage)

        let conversationId = UUID()
        let messageId = UUID()
        let createdAt = Date()
        let durableSnapshot = MessageSnapshot(
            id: messageId,
            conversationId: conversationId,
            seq: 1,
            isDeleted: false,
            role: .assistant,
            text: "Durable",
            createdAt: createdAt,
            updatedAt: createdAt
        )

        try await storage.messages.upsert(durableSnapshot)

        let tempSnapshot = TempMessageSnapshot(
            id: messageId,
            conversationId: conversationId,
            role: .assistant,
            text: "Temp",
            createdAt: createdAt,
            updatedAt: createdAt
        )

        try await client.tempHistory.createMessage(tempSnapshot)
        try await client.tempHistory.promoteMessage(tempSnapshot, durableSnapshot)

        let context = ModelContext(storage.modelContainer)
        let tempFetch = FetchDescriptor<TempMessage>(predicate: #Predicate { $0.id == messageId })
        XCTAssertTrue(try context.fetch(tempFetch).isEmpty)
    }
}
