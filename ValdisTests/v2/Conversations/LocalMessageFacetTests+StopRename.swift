import XCTest
@testable import Valdis

extension LocalMessageFacetTests {
    func testDelayedStopUpdatePreservesRenamedTitleOnClient() async throws {
        let server = try Storage.makeInMemoryTestStorage()
        let client = try Storage.makeInMemoryTestStorage()
        let id = try await server.conversations.create(title: "Before", createdAt: localFacetFixedDate, state: .streaming)
        try await client.conversations.create(id: id, title: "Before", createdAt: localFacetFixedDate, state: .streaming)

        let receiver = ServerBackedMessageFacet(
            conversations: .live(storageClient: .live(storage: client)), eventEmitter: TestEventEmitter()
        )
        let stopReady = expectation(description: "Stop DTO formed")
        let releaseStop = AsyncStream<Void>.makeStream()
        defer { releaseStop.continuation.finish() }
        let stopEmitter = TestEventEmitter(receiver: receiver, beforeConversationStateChanged: {
            stopReady.fulfill()
            var gate = releaseStop.stream.makeAsyncIterator()
            _ = await gate.next()
        })
        let messages = LocalMessageFacet(
            conversationRepo: server.conversations, messageRepo: server.messages,
            inferenceRunner: InferenceRunnerStub(), eventEmitter: stopEmitter,
            runtimeStore: ConversationRuntimeStore(), dateProvider: .live
        )
        let conversations = LocalConversationsFacet(
            conversations: .live(storageClient: .live(storage: server)), eventEmitter: TestEventEmitter(receiver: receiver),
            withConversationDeletion: { id, delete in try await messages.withConversationDeletion(id, delete: delete) },
            dateProvider: .live
        )

        let stop = Task { await messages.cancelActiveInference(conversationId: id) }
        await fulfillment(of: [stopReady], timeout: 5)
        try await conversations.editConversation(id: id, title: "After")
        let renamed = try await client.conversations.snapshot(id)
        XCTAssertEqual(renamed?.title, "After")
        releaseStop.continuation.finish()
        await stop.value

        let final = try await client.conversations.snapshot(id)
        XCTAssertEqual(final?.title, "After")
        XCTAssertEqual(final?.state, .idle)
    }
}
