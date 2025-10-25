import XCTest
import SwiftData
@testable import Valdis

final class WorkflowConversationsClientTests: XCTestCase {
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
        let configuration = ModelConfiguration(
            schema: schema,
            isStoredInMemoryOnly: true
        )
        let container = try ModelContainer(
            for: schema,
            configurations: [configuration]
        )
        return Storage(container: container)
    }

    func testListOrderedByActivityMergesTempAndDurable() async throws {
        let storage = try makeStorage()
        let workflowStorage = WorkflowStorageClient.live(storage: storage)

        let earlier = Date(timeIntervalSince1970: 1_700_000_000)
        let later = Date(timeIntervalSince1970: 1_700_000_100)

        let durable = ConversationSnapshot(
            id: UUID(),
            title: "Durable",
            createdAt: earlier,
            lastActivityAt: earlier,
            state: .idle,
            isDeleted: false
        )
        try await storage.conversations.upsert(durable)

        let temp = TempConversationSnapshot(
            id: UUID(),
            title: "Temp",
            createdAt: later,
            lastActivityAt: later,
            state: .sending
        )
        try await storage.tempConversations.create(temp)

        let snapshots = try await workflowStorage.conversations.listOrderedByActivity()
        XCTAssertEqual(snapshots.count, 2)
        XCTAssertEqual(snapshots[0].id, temp.id)
        XCTAssertEqual(snapshots[1].id, durable.id)
    }

    func testListOrderedByActivityDeduplicatesByLastActivityAndIdentifier() async throws {
        let storage = try makeStorage()
        let workflowStorage = WorkflowStorageClient.live(storage: storage)

        let timestamp = Date(timeIntervalSince1970: 1_700_100_000)
        let identifier = UUID()

        let durable = ConversationSnapshot(
            id: identifier,
            title: "Primary",
            createdAt: timestamp,
            lastActivityAt: timestamp,
            state: .idle,
            isDeleted: false
        )
        try await storage.conversations.upsert(durable)

        let temp = TempConversationSnapshot(
            id: identifier,
            title: "Temp",
            createdAt: timestamp,
            lastActivityAt: timestamp,
            state: .sending
        )
        try await storage.tempConversations.create(temp)

        let snapshots = try await workflowStorage.conversations.listOrderedByActivity()
        XCTAssertEqual(snapshots.map(\.id), [identifier])
        XCTAssertEqual(snapshots.first?.title, durable.title)
    }
}
