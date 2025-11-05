import XCTest
@testable import Valdis

final class InferenceContextStoreTests: XCTestCase {
    func testStoresConnectionMetadataAlongsideInference() async {
        let store = InferenceContextStore()
        let conversationId = UUID()
        let connectionId = UUID()
        let inferenceId = UUID()

        await store.setActive(
            conversationId: conversationId,
            inferenceId: inferenceId,
            connectionId: connectionId
        )

        let storedConnection = await store.activeConnectionId(for: conversationId)
        let storedInference = await store.activeInferenceId(for: conversationId)

        XCTAssertEqual(storedConnection, connectionId)
        XCTAssertEqual(storedInference, inferenceId)
    }

    func testCancelAllRemovesTrackedConversations() async {
        let store = InferenceContextStore()
        let connectionId = UUID()
        let firstConversation = UUID()
        let secondConversation = UUID()

        await store.setActive(
            conversationId: firstConversation,
            inferenceId: UUID(),
            connectionId: connectionId
        )
        await store.setActive(
            conversationId: secondConversation,
            inferenceId: UUID(),
            connectionId: connectionId
        )

        await store.cancelAll(connectionId: connectionId)

        let conversations = await store.conversations(for: connectionId)
        let firstActive = await store.activeInferenceId(for: firstConversation)
        let secondActive = await store.activeInferenceId(for: secondConversation)

        XCTAssertTrue(conversations.isEmpty)
        XCTAssertNil(firstActive)
        XCTAssertNil(secondActive)
    }

    func testCancelMatchingConnection() async {
        let store = InferenceContextStore()
        let conversationId = UUID()
        let originalConnection = UUID()
        let replacementConnection = UUID()

        await store.setActive(
            conversationId: conversationId,
            inferenceId: UUID(),
            connectionId: originalConnection
        )

        let removed = await store.cancel(
            conversationId: conversationId,
            matching: originalConnection
        )

        XCTAssertTrue(removed)
        let connectionAfterRemoval = await store.activeConnectionId(for: conversationId)
        XCTAssertNil(connectionAfterRemoval)

        await store.setActive(
            conversationId: conversationId,
            inferenceId: UUID(),
            connectionId: replacementConnection
        )

        let skipped = await store.cancel(
            conversationId: conversationId,
            matching: originalConnection
        )

        XCTAssertFalse(skipped)
        let connectionAfterSkip = await store.activeConnectionId(for: conversationId)
        XCTAssertEqual(connectionAfterSkip, replacementConnection)
    }
}
