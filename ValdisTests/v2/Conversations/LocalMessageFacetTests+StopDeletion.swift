import XCTest
@testable import Valdis

extension LocalMessageFacetTests {
    func testLateStopDoesNotRestoreDeletedConversationOnClient() async throws {
        let stopReachedBoundary = expectation(description: "Stop returned or entered publication")
        let release = AsyncStream<Void>.makeStream()
        defer { release.continuation.finish() }
        let publishing = LockedValue(false)
        let fixture = try await StopDeletionFixture(beforeConversationStateChanged: {
            publishing.set(true)
            stopReachedBoundary.fulfill()
            var gate = release.stream.makeAsyncIterator()
            _ = await gate.next()
        })
        let stopped = expectation(description: "Stop finished")
        try await fixture.delete(beforeDelete: {
            Task {
                await fixture.messages.cancelActiveInference(conversationId: fixture.id)
                if !publishing.get() { stopReachedBoundary.fulfill() }
                stopped.fulfill()
            }
            let result = await XCTWaiter.fulfillment(of: [stopReachedBoundary], timeout: 5)
            XCTAssertEqual(result, .completed)
        })
        let deletedOnClient = try await fixture.client.conversations.deletionState(for: fixture.id)
        XCTAssertEqual(deletedOnClient, true)
        release.continuation.finish()
        await fulfillment(of: [stopped], timeout: 5)

        let visibleOnClient = try await fixture.client.conversations.listOrderedByActivity().map(\.id)
        XCTAssertFalse(visibleOnClient.contains(fixture.id), "Deleted conversation reappeared on the client after Stop")
        let changes = await fixture.emitter.stateChanges
        XCTAssertTrue(changes.isEmpty, "Stop published despite closed admission")
    }

    func testDeletionWaitsForAdmittedStopToPublishIdle() async throws {
        let publishing = expectation(description: "Stop entered publication")
        let release = AsyncStream<Void>.makeStream()
        defer { release.continuation.finish() }
        let fixture = try await StopDeletionFixture(beforeConversationStateChanged: {
            publishing.fulfill()
            var gate = release.stream.makeAsyncIterator()
            _ = await gate.next()
        })
        let stop = Task { await fixture.messages.cancelActiveInference(conversationId: fixture.id) }
        await fulfillment(of: [publishing], timeout: 5)

        let requested = expectation(description: "Delete requested")
        let earlyDelete = expectation(description: "Delete overtook Stop publication")
        earlyDelete.isInverted = true
        let deletion = Task {
            try await fixture.delete(onRequest: { requested.fulfill() }, beforeDelete: {
                let clientState = try await fixture.client.conversations.snapshot(fixture.id)?.state
                if clientState != .idle { earlyDelete.fulfill() }
                XCTAssertEqual(clientState, .idle)
            })
        }
        await fulfillment(of: [requested], timeout: 5)
        await fulfillment(of: [earlyDelete], timeout: 0.2)
        release.continuation.finish()
        await stop.value
        try await deletion.value
        let deleted = try await fixture.client.conversations.deletionState(for: fixture.id)
        XCTAssertEqual(deleted, true)
    }

    func testFailedDeletionHonorsConcurrentStopOfSurvivingStreamingConversation() async throws {
        let fixture = try await StopDeletionFixture()
        do {
            try await fixture.delete(beforeDelete: {
                await fixture.messages.cancelActiveInference(conversationId: fixture.id)
                let changes = await fixture.emitter.stateChanges
                XCTAssertTrue(changes.isEmpty)
                throw AppError(code: .storage(.conversationDeleteFailed))
            })
            XCTFail("Expected deletion failure")
        } catch let error as AppError {
            XCTAssertEqual(error.code, .storage(.conversationDeleteFailed))
        }
        let changes = await fixture.emitter.stateChanges.map(\.state)
        let survivor = try await fixture.client.conversations.snapshot(fixture.id)
        XCTAssertEqual(changes, [.idle])
        XCTAssertEqual(survivor?.state, .idle)
        XCTAssertEqual(survivor?.isDeleted, false)
    }
}

private struct StopDeletionFixture: Sendable {
    let id = UUID()
    let server: Storage
    let client: Storage
    let messages: LocalMessageFacet
    let emitter: TestEventEmitter

    init(beforeConversationStateChanged: @escaping @Sendable () async -> Void = {}) async throws {
        server = try Storage.makeInMemoryTestStorage()
        client = try Storage.makeInMemoryTestStorage()
        try await server.conversations.create(id: id, state: .streaming)
        try await client.conversations.create(id: id, state: .streaming)
        let receiver = ServerBackedMessageFacet(conversations: .live(storageClient: .live(storage: client)),
                                                conversationDeletion: deletionClient(client), eventEmitter: TestEventEmitter())
        emitter = TestEventEmitter(receiver: receiver, beforeConversationStateChanged: beforeConversationStateChanged)
        messages = LocalMessageFacet(conversationRepo: server.conversations, messageRepo: server.messages,
                                     inferenceRunner: InferenceRunnerStub(), eventEmitter: emitter,
                                     runtimeStore: ConversationRuntimeStore(), dateProvider: .live)
    }

    func delete(onRequest: @escaping @Sendable () -> Void = {},
                beforeDelete: @escaping @Sendable () async throws -> Void) async throws {
        let conversations = LocalConversationsFacet(
            conversations: .live(storageClient: .live(storage: server)), conversationDeletion: deletionClient(server),
            eventEmitter: emitter, withConversationDeletion: { id, delete in
                onRequest()
                try await messages.withConversationDeletion(id) {
                    try await beforeDelete()
                    try await delete()
                }
            }, dateProvider: .live
        )
        try await conversations.deleteConversation(id: id)
    }
}

private func deletionClient(_ storage: Storage) -> ConversationDeletionClient {
    let client = StorageClient.live(storage: storage)
    return .live(conversations: .live(storageClient: client), messages: .live(
        messages: .live(repo: storage.messages), attachments: .live(storageAttachments: client.attachments)))
}
