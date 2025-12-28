import FoundationModels
import XCTest
@testable import Valdis

final class ConversationRuntimeStoreTests: XCTestCase {
    func testStoresActiveInference() async {
        let store = ConversationRuntimeStore()
        let conversationId = UUID()
        let inferenceId = UUID()

        await store.setActive(
            conversationId: conversationId,
            inferenceId: inferenceId
        )

        let storedInference = await store.activeInferenceId(for: conversationId)

        XCTAssertEqual(storedInference, inferenceId)
        let hasActive = await store.hasActiveInference(for: conversationId)
        XCTAssertTrue(hasActive)
    }

    func testCancelClearsConversation() async {
        let store = ConversationRuntimeStore()
        let conversationId = UUID()

        await store.setActive(
            conversationId: conversationId,
            inferenceId: UUID()
        )

        await store.cancelInference(conversationId: conversationId)

        let hasActive = await store.hasActiveInference(for: conversationId)
        XCTAssertFalse(hasActive)
        let clearedInference = await store.activeInferenceId(for: conversationId)
        XCTAssertNil(clearedInference)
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
        let summarizerSession = makeSession(instructions: "summary")

        await store.setConversationSession(conversationSession, instructions: "conversation", for: conversationId)
        await store.setSummarizerSession(summarizerSession, instructions: "summary", for: conversationId)

        let storedConversation = await store.conversationSession(for: conversationId, instructions: "conversation")
        let storedSummarizer = await store.summarizerSession(for: conversationId, instructions: "summary")

        XCTAssertTrue(storedConversation === conversationSession)
        XCTAssertTrue(storedSummarizer === summarizerSession)
    }

    func testCancelClearsInferenceButKeepsSessions() async {
        let store = ConversationRuntimeStore()
        let conversationId = UUID()
        let inferenceId = UUID()
        let session = makeSession(instructions: "reuse")

        await store.setConversationSession(session, instructions: "reuse", for: conversationId)
        await store.setActive(conversationId: conversationId, inferenceId: inferenceId)

        await store.cancelInference(conversationId: conversationId)

        let activeInference = await store.activeInferenceId(for: conversationId)
        XCTAssertNil(activeInference)
        let storedSession = await store.conversationSession(for: conversationId, instructions: "reuse")
        XCTAssertTrue(storedSession === session)
    }

    func testClearSessionsRemovesStoredSessions() async {
        let store = ConversationRuntimeStore()
        let conversationId = UUID()
        let session = makeSession(instructions: "conversation")
        let summarizer = makeSession(instructions: "summary")

        await store.setConversationSession(session, instructions: "conversation", for: conversationId)
        await store.setSummarizerSession(summarizer, instructions: "summary", for: conversationId)

        await store.clearSessions(for: conversationId)

        let storedConversation = await store.conversationSession(for: conversationId, instructions: "conversation")
        let storedSummarizer = await store.summarizerSession(for: conversationId, instructions: "summary")
        XCTAssertNil(storedConversation)
        XCTAssertNil(storedSummarizer)
        XCTAssertNil(await store.activeInferenceId(for: conversationId))
    }

    func testConversationSessionIsClearedWhenInstructionsDiffer() async {
        let store = ConversationRuntimeStore()
        let conversationId = UUID()
        let session = makeSession(instructions: "conversation")

        await store.setConversationSession(session, instructions: "conversation", for: conversationId)

        let cached = await store.conversationSession(for: conversationId, instructions: "other")
        XCTAssertNil(cached)

        let afterMismatch = await store.conversationSession(for: conversationId, instructions: "conversation")
        XCTAssertNil(afterMismatch, "Session should be cleared after instruction mismatch")
    }
}

private func makeSession(instructions: String) -> LanguageModelSession {
    LanguageModelSession(model: SystemLanguageModel.default) {
        instructions
    }
}
