import SwiftData
import Vapor
import XCTest
@testable import Valdis

final class ServerBackedMessageFacetTests: XCTestCase {
    func testStageCreatesTempAndDurableConversation() async throws {
        let storage = try Storage.makeInMemoryTestStorage()
        let storageClient = StorageClient.live(storage: storage)
        let conversationsClient = ConversationsClient.live(storageClient: storageClient)
        let recorder = ChatClientRecorder()
        let chatClient = recorder.makeClient()
        let facet = ServerBackedMessageFacet(
            conversations: conversationsClient,
            tempHistory: storageClient.tempHistory,
            chatClient: chatClient,
            eventEmitter: NoopEventEmitter(),
            dateProvider: .init(now: { Date(timeIntervalSince1970: 1_700_000_000) })
        )

        let conversationID = UUID()
        let messageID = UUID()
        let descriptor = ProviderDescriptor(id: UUID(), kind: .serverBacked)
        let createdAt = Date(timeIntervalSince1970: 1_700_000_000)

        let request = ServerBackedMessageStageRequest(
            descriptor: descriptor,
            conversationID: conversationID,
            messageID: messageID,
            text: "Hello",
            createdAt: createdAt,
            isNewConversation: true
        )

        try await facet.stage(request)

        let durable = try await storage.conversations.snapshot(conversationID)
        XCTAssertNotNil(durable)
        XCTAssertEqual(durable?.state, .sending)

        let tempConversations = try await storage.tempConversations.listOrderedByActivity()
        XCTAssertTrue(tempConversations.contains { $0.id == conversationID })

        let tempMessage = try await fetchTempMessage(id: messageID, storage: storage)
        XCTAssertEqual(tempMessage?.id, messageID)
        XCTAssertEqual(tempMessage?.text, "Hello")
        XCTAssertEqual(tempMessage?.isAcknowledged, false)
    }

    func testSubmitDispatchesThroughChatClient() async throws {
        let storage = try Storage.makeInMemoryTestStorage()
        let storageClient = StorageClient.live(storage: storage)
        let conversationsClient = ConversationsClient.live(storageClient: storageClient)
        let recorder = ChatClientRecorder()
        let chatClient = recorder.makeClient()
        let facet = ServerBackedMessageFacet(
            conversations: conversationsClient,
            tempHistory: storageClient.tempHistory,
            chatClient: chatClient,
            eventEmitter: NoopEventEmitter(),
            dateProvider: .init(now: { Date(timeIntervalSince1970: 1_700_000_000) })
        )

        let conversationID = UUID()
        let descriptor = ProviderDescriptor(id: UUID(), kind: .serverBacked)
        let createdAt = Date(timeIntervalSince1970: 1_700_000_100)

        try await facet.stage(
            ServerBackedMessageStageRequest(
                descriptor: descriptor,
                conversationID: conversationID,
                messageID: UUID(),
                text: "Hello",
                createdAt: createdAt,
                isNewConversation: true
            )
        )

        let messageID = UUID()
        _ = try await facet.submit(
            ServerBackedMessageSubmitRequest(
                descriptor: descriptor,
                conversationID: conversationID,
                requestID: messageID,
                items: [.init(text: "Hello", id: messageID)],
                model: "gpt",
                params: nil
            )
        )

        let recorded = await recorder.recorded
        XCTAssertEqual(recorded.count, 1)
        XCTAssertEqual(recorded.first?.event.conversation_id, conversationID)
        XCTAssertEqual(recorded.first?.event.items.first?.id, messageID)
        XCTAssertEqual(recorded.first?.event.request_id, messageID)

        let snapshot = try await storage.conversations.snapshot(conversationID)
        XCTAssertEqual(snapshot?.state, .streaming)
    }

    func testHandleMessageCreatedPromotesRecords() async throws {
        let storage = try Storage.makeInMemoryTestStorage()
        let storageClient = StorageClient.live(storage: storage)
        let conversationsClient = ConversationsClient.live(storageClient: storageClient)
        let recorder = ChatClientRecorder()
        let chatClient = recorder.makeClient()
        let facet = ServerBackedMessageFacet(
            conversations: conversationsClient,
            tempHistory: storageClient.tempHistory,
            chatClient: chatClient,
            eventEmitter: NoopEventEmitter(),
            dateProvider: .init(now: { Date(timeIntervalSince1970: 1_700_000_000) })
        )

        let conversationID = UUID()
        try await storage.conversations.create(
            id: conversationID,
            createdAt: Date(),
            state: .sending
        )

        let event = ConversationItemAddedEvent(
            conversationID: conversationID,
            messageID: UUID(),
            seq: 1,
            role: .assistant,
            text: "Hi there",
            createdAt: Date(timeIntervalSince1970: 1_700_000_200),
            updatedAt: Date(timeIntervalSince1970: 1_700_000_200),
            isDeleted: false
        )

        await facet.handleMessageCreated(event)

        let durableMessage = try await storage.messages.getSnapshot(event.messageID)
        XCTAssertEqual(durableMessage?.text, "Hi there")
        XCTAssertEqual(durableMessage?.role, .assistant)

        let tempExists = try await fetchTempMessage(id: event.messageID, storage: storage)
        XCTAssertNil(tempExists)

        let activity = try await storage.conversations.snapshot(conversationID)
        XCTAssertEqual(activity?.lastActivityAt, event.updatedAt)
    }

    func testCancellationKeepsSendingStateWhileMessagesPending() async throws {
        let storage = try Storage.makeInMemoryTestStorage()
        let storageClient = StorageClient.live(storage: storage)
        let conversationsClient = ConversationsClient.live(storageClient: storageClient)
        let descriptor = ProviderDescriptor(id: UUID(), kind: .serverBacked)

        let chatClient = ChatClient(
            submit: { _, _ in throw CancellationError() },
            cancelActive: { _, _ in },
            registerTerminalEvent: { _ in },
            requiresConnection: { _ in false },
            reset: {}
        )

        let facet = ServerBackedMessageFacet(
            conversations: conversationsClient,
            tempHistory: storageClient.tempHistory,
            chatClient: chatClient,
            eventEmitter: NoopEventEmitter(),
            dateProvider: .init(now: { Date(timeIntervalSince1970: 1_700_000_300) })
        )

        let conversationID = UUID()
        let messageID = UUID()
        let createdAt = Date(timeIntervalSince1970: 1_700_000_300)

        try await facet.stage(
            ServerBackedMessageStageRequest(
                descriptor: descriptor,
                conversationID: conversationID,
                messageID: messageID,
                text: "Hello",
                createdAt: createdAt,
                isNewConversation: true
            )
        )

        do {
            _ = try await facet.submit(
                ServerBackedMessageSubmitRequest(
                    descriptor: descriptor,
                    conversationID: conversationID,
                    requestID: UUID(),
                    items: [.init(text: "Hello", id: messageID)],
                    model: "gpt",
                    params: nil
                )
            )
            XCTFail("Expected cancellation")
        } catch is CancellationError {
            // expected
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        let snapshot = try await storage.conversations.snapshot(conversationID)
        XCTAssertEqual(snapshot?.state, .sending)
    }
}

private func fetchTempMessage(id: UUID, storage: Valdis.Storage) async throws -> TempMessageSnapshot? {
    let context = ModelContext(storage.modelContainer)
    let fetch = FetchDescriptor<TempMessage>(predicate: #Predicate { $0.id == id })
    return try context.fetch(fetch).first?.toSnapshot()
}

private struct NoopEventEmitter: RealtimeEventEmitting {
    func sendMessageIgnored(id: UUID, connectionId: UUID) async {}

    func sendMessageCreated(
        _ dto: MessageDTO,
        conversationId: UUID,
        initiating: UUID?
    ) async throws {}

    func sendMessageUpdated(
        _ dto: MessageDTO,
        conversationId: UUID,
        initiating: UUID?
    ) async throws {}

    func sendConversationStateChanged(
        _ dto: ConversationDTO,
        excluding: UUID?
    ) async {}

    func broadcastToAllConnections(
        _ event: any RealtimeEvent,
        excluding: UUID?
    ) async {}

    func sendError(
        msg: String,
        ws: WebSocket?,
        connectionId: UUID?,
        details: [String : String]
    ) async {}
}

private actor ChatClientRecorder {
    private var values: [(event: ConversationItemsCreateEvent, descriptor: ProviderDescriptor)] = []

    nonisolated func makeClient() -> ChatClient {
        let recorder = self
        return ChatClient(
            submit: { event, descriptor in
                await recorder.record(event: event, descriptor: descriptor)
            },
            cancelActive: { _, _ in },
            registerTerminalEvent: { _ in },
            requiresConnection: { _ in false },
            reset: {}
        )
    }

    func record(event: ConversationItemsCreateEvent, descriptor: ProviderDescriptor) {
        values.append((event, descriptor))
    }

    var recorded: [(event: ConversationItemsCreateEvent, descriptor: ProviderDescriptor)] {
        get async { values }
    }
}
