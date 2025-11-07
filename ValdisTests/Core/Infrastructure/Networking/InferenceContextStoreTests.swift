import XCTest
@testable import Valdis

final class InferenceContextStoreTests: XCTestCase {
    func testStoresActiveInference() async {
        let store = InferenceContextStore()
        let conversationId = UUID()
        let inferenceId = UUID()

        await store.setActive(
            conversationId: conversationId,
            inferenceId: inferenceId,
            cancellation: nil
        )

        let storedInference = await store.activeInferenceId(for: conversationId)

        XCTAssertEqual(storedInference, inferenceId)
        let hasActive = await store.hasActiveInference(for: conversationId)
        XCTAssertTrue(hasActive)
    }

    func testCancelClearsConversation() async {
        let store = InferenceContextStore()
        let conversationId = UUID()

        await store.setActive(
            conversationId: conversationId,
            inferenceId: UUID(),
            cancellation: nil
        )

        await store.cancel(conversationId: conversationId)

        let hasActive = await store.hasActiveInference(for: conversationId)
        XCTAssertFalse(hasActive)
        let clearedInference = await store.activeInferenceId(for: conversationId)
        XCTAssertNil(clearedInference)
    }

    func testClearRemovesMatchingInferenceOnly() async {
        let store = InferenceContextStore()
        let conversationId = UUID()
        let tracked = UUID()
        let other = UUID()

        await store.setActive(
            conversationId: conversationId,
            inferenceId: tracked,
            cancellation: nil
        )

        let skipped = await store.clear(
            conversationId: conversationId,
            inferenceId: other
        )
        XCTAssertFalse(skipped)
        let stillTracked = await store.activeInferenceId(for: conversationId)
        XCTAssertEqual(stillTracked, tracked)

        let removed = await store.clear(
            conversationId: conversationId,
            inferenceId: tracked
        )
        XCTAssertTrue(removed)
        let cleared = await store.activeInferenceId(for: conversationId)
        XCTAssertNil(cleared)
    }
}
