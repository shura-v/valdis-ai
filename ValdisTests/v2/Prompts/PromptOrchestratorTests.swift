import XCTest
@testable import Valdis

final class PromptOrchestratorTests: XCTestCase {
    func testTextModeIncludesCustomPromptAndTrimsHistory() async {
        let orchestrator = PromptOrchestrator(promptTemplates: .live(appName: "TestApp"))
        let config = PromptOrchestratorConfig(
            historyLimit: 4,
            contextWindowTokens: 8_192,
            tokenizer: .init { _ in 128 }
        )
        let params = LLMParams(maxContextMessages: 2, userCustomPrompt: "  stay short ")
        let history = makeHistory([
            (.user, "First message"),
            (.assistant, "Assistant reply"),
            (.user, "  Latest question ")
        ])

        let envelope = await orchestrator.makeEnvelope(
            mode: .text,
            language: "ru",
            history: history,
            params: params,
            config: config
        )

        XCTAssertEqual(envelope.mode, .text)
        XCTAssertEqual(envelope.systemPrompts.count, 2)
        XCTAssertTrue(envelope.systemPrompts[0].content.contains("ru"))
        XCTAssertEqual(envelope.systemPrompts[1].content, "stay short")
        XCTAssertEqual(envelope.history.count, 2)
        XCTAssertEqual(envelope.history[0].content, "Assistant reply")
        XCTAssertEqual(envelope.history[1].content, "Latest question")
        XCTAssertEqual(envelope.numKeepTokens, 192)
    }

    func testVoiceModeAddsVoicePromptAndClampNumKeep() async {
        let orchestrator = PromptOrchestrator(promptTemplates: .live(appName: "TestApp"))
        let config = PromptOrchestratorConfig(
            historyLimit: 10,
            contextWindowTokens: 400,
            tokenizer: .init { _ in 500 }
        )
        let history = makeHistory([
            (.user, "Tell me a story")
        ])

        let envelope = await orchestrator.makeEnvelope(
            mode: .voice,
            language: "en",
            history: history,
            params: nil,
            config: config
        )

        XCTAssertEqual(envelope.systemPrompts.count, 1)
        XCTAssertTrue(envelope.systemPrompts.first?.content.contains("VOICE MODE") ?? false)
        XCTAssertEqual(envelope.history.first?.content, "Tell me a story")
        XCTAssertEqual(envelope.numKeepTokens, 200) // min(count + padding, num_ctx / 2)
    }

    func testTitleModeOmitsCustomPrompt() async {
        let orchestrator = PromptOrchestrator(promptTemplates: .live(appName: "TestApp"))
        let config = PromptOrchestratorConfig(
            historyLimit: 5,
            contextWindowTokens: 2_048,
            tokenizer: .init { _ in 256 }
        )
        let params = LLMParams(userCustomPrompt: "should be ignored")

        let envelope = await orchestrator.makeEnvelope(
            mode: .title,
            language: "es",
            history: [],
            params: params,
            config: config
        )

        XCTAssertEqual(envelope.systemPrompts.count, 0)
        XCTAssertEqual(envelope.history.count, 1)
        XCTAssertEqual(envelope.history.last?.role, .user)
        XCTAssertTrue(envelope.history.last?.content.contains("title generator") ?? false)
        XCTAssertEqual(envelope.numKeepTokens, 320)
    }
}

private extension PromptOrchestratorTests {
    func makeHistory(_ entries: [(MessageRole, String)]) -> [MessageSnapshot] {
        entries.enumerated().map { index, entry in
            MessageSnapshot(
                id: UUID(),
                conversationId: UUID(),
                seq: index,
                role: entry.0,
                text: entry.1,
                createdAt: Date(),
                updatedAt: Date()
            )
        }
    }
}
