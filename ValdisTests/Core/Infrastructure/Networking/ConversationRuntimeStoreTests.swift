import XCTest
@testable import Valdis

final class ConversationRuntimeStoreTests: XCTestCase {
    func testStoresActiveInference() async {
        let store = ConversationRuntimeStore()
        let conversationId = UUID()
        let inferenceId = UUID()
        let responseID = UUID()

        await store.setActive(
            conversationId: conversationId,
            inferenceId: inferenceId,
            responseID: responseID
        )

        let storedInference = await store.activeInferenceId(for: conversationId)
        let storedResponse = await store.activeResponseID(for: conversationId)

        XCTAssertEqual(storedInference, inferenceId)
        XCTAssertEqual(storedResponse, responseID)
        let hasActive = await store.hasActiveInference(for: conversationId)
        XCTAssertTrue(hasActive)
    }

    func testCancelStopsTrackedTaskButKeepsInferenceIdentityUntilTerminalCleanup() async {
        let store = ConversationRuntimeStore()
        let conversationId = UUID()
        let inferenceId = UUID()

        await store.setActive(
            conversationId: conversationId,
            inferenceId: inferenceId
        )

        await store.cancelInference(conversationId: conversationId)

        let hasActive = await store.hasActiveInference(for: conversationId)
        XCTAssertTrue(hasActive)
        let trackedInference = await store.activeInferenceId(for: conversationId)
        XCTAssertEqual(trackedInference, inferenceId)
    }

    func testClearRemovesMatchingInferenceOnly() async {
        let store = ConversationRuntimeStore()
        let conversationId = UUID()
        let tracked = UUID()
        let other = UUID()

        await store.setActive(
            conversationId: conversationId,
            inferenceId: tracked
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

    func testStoresLanguageModelSessionsPerConversation() async {
        let store = ConversationRuntimeStore()
        let conversationId = UUID()
        let conversationSession = makeSession(instructions: "conversation")

        await store.setConversationSession(conversationSession, for: conversationId)

        let storedConversation = await store.conversationSession(for: conversationId)

        XCTAssertTrue(storedConversation === conversationSession)
    }

    func testCancelClearsInferenceButKeepsSessions() async {
        let store = ConversationRuntimeStore()
        let conversationId = UUID()
        let inferenceId = UUID()
        let session = makeSession(instructions: "reuse")

        await store.setConversationSession(session, for: conversationId)
        await store.setActive(conversationId: conversationId, inferenceId: inferenceId)

        await store.cancelInference(conversationId: conversationId)

        let activeInference = await store.activeInferenceId(for: conversationId)
        XCTAssertEqual(activeInference, inferenceId)
        let storedSession = await store.conversationSession(for: conversationId)
        XCTAssertTrue(storedSession === session)
    }

    func testClearSessionsRemovesStoredSessions() async {
        let store = ConversationRuntimeStore()
        let conversationId = UUID()
        let session = makeSession(instructions: "conversation")

        await store.setConversationSession(session, for: conversationId)

        await store.clearSessions(for: conversationId)

        let storedConversation = await store.conversationSession(for: conversationId)
        XCTAssertNil(storedConversation)
        let clearedInference = await store.activeInferenceId(for: conversationId)
        XCTAssertNil(clearedInference)
    }

    func testRequestToolSkipRequiresMatchingActiveResponseWhenProvided() async {
        let store = ConversationRuntimeStore()
        let conversationId = UUID()
        let inferenceId = UUID()
        let responseID = UUID()

        await store.setActive(
            conversationId: conversationId,
            inferenceId: inferenceId,
            responseID: responseID
        )

        let staleMarked = await store.requestToolSkip(
            conversationId: conversationId,
            responseID: UUID()
        )
        XCTAssertFalse(staleMarked)
        let staleSkipState = await store.shouldSkipTools(
            conversationId: conversationId,
            inferenceId: inferenceId
        )
        XCTAssertFalse(staleSkipState)

        let marked = await store.requestToolSkip(
            conversationId: conversationId,
            responseID: responseID
        )
        XCTAssertTrue(marked)
        let activeSkipState = await store.shouldSkipTools(
            conversationId: conversationId,
            inferenceId: inferenceId
        )
        XCTAssertTrue(activeSkipState)
    }

    func testSetActiveResetsSkipToolsState() async {
        let store = ConversationRuntimeStore()
        let conversationId = UUID()
        let firstInferenceId = UUID()
        let secondInferenceId = UUID()

        await store.setActive(
            conversationId: conversationId,
            inferenceId: firstInferenceId,
            responseID: UUID()
        )
        _ = await store.requestToolSkip(conversationId: conversationId)

        await store.setActive(
            conversationId: conversationId,
            inferenceId: secondInferenceId,
            responseID: UUID()
        )

        let oldInferenceSkip = await store.shouldSkipTools(
            conversationId: conversationId,
            inferenceId: firstInferenceId
        )
        XCTAssertFalse(oldInferenceSkip)
        let newInferenceSkip = await store.shouldSkipTools(
            conversationId: conversationId,
            inferenceId: secondInferenceId
        )
        XCTAssertFalse(newInferenceSkip)
    }
}

private func makeSession(instructions: String) -> StatefulSession {
    FakeStatefulSession(label: instructions)
}

private final class FakeStatefulSession: StatefulSession, @unchecked Sendable {
    let label: String
    init(label: String) {
        self.label = label
    }
}
