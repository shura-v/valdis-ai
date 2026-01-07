import XCTest
@testable import Valdis

final class PromptOrchestratorTests: XCTestCase {
    func testTextModeIncludesCustomPromptAndTrimsHistory() async {
        let orchestrator = PromptOrchestrator(promptTemplates: .testValue)
        let tokenCounter = PromptOrchestratorConfig.TokenCounter { value in
            var total = 0
            if value.contains("GLOBAL_PROMPT") { total += 2 }
            if value.contains("TEXT_PROMPT") { total += 2 }
            if value.contains("stay short") { total += 1 }
            if value.contains("First message") { total += 3 }
            if value.contains("Assistant reply") { total += 3 }
            if value.contains("Latest question") { total += 2 }
            return total
        }
        let config = PromptOrchestratorConfig(
            contextBudgetTokens: 9,
            tokenizer: tokenCounter
        )
        let params = LLMParams(userCustomPrompt: "  stay short ")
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
        XCTAssertEqual(envelope.systemPrompts.count, 3)
        XCTAssertEqual(envelope.systemPrompts[0].content, "GLOBAL_PROMPT")
        XCTAssertEqual(envelope.systemPrompts[1].content, "TEXT_PROMPT")
        XCTAssertEqual(envelope.systemPrompts[2].content, "stay short")
        XCTAssertEqual(envelope.history.count, 1)
        XCTAssertEqual(envelope.history[0].content, "Latest question")
        XCTAssertEqual(envelope.numKeepTokens, 4)
    }

    func testVoiceModeAddsVoicePromptAndClampNumKeep() async {
        let orchestrator = PromptOrchestrator(promptTemplates: .live(appName: "TestApp"))
        let config = PromptOrchestratorConfig(
            contextBudgetTokens: 400,
            tokenizer: .init { value in
                if value.lowercased().contains("voice mode") { return 300 }
                return 10
            }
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
        XCTAssertTrue(
            envelope.systemPrompts.first.map { $0.content.lowercased().contains("voice mode") } ?? false
        )
        XCTAssertEqual(envelope.history.first?.content, "Tell me a story")
        XCTAssertEqual(envelope.numKeepTokens, 200) // min(count + padding, num_ctx / 2)
    }

    func testTitleModeOmitsCustomPrompt() async {
        let orchestrator = PromptOrchestrator(promptTemplates: .testValue)
        let config = PromptOrchestratorConfig(
            contextBudgetTokens: 2_048,
            tokenizer: .init { value in
                if value.contains("TITLE_PROMPT") { return 256 }
                if value.contains("GLOBAL_PROMPT") { return 256 }
                return 24
            }
        )
        let params = LLMParams(userCustomPrompt: "should be ignored")

        let envelope = await orchestrator.makeEnvelope(
            mode: .title,
            language: "es",
            history: [],
            params: params,
            config: config
        )

        XCTAssertEqual(envelope.systemPrompts.count, 1)
        XCTAssertEqual(envelope.systemPrompts.first?.content, "GLOBAL_PROMPT")
        XCTAssertEqual(envelope.history.count, 1)
        XCTAssertEqual(envelope.history.last?.role, .user)
        XCTAssertEqual(envelope.history.last?.content, "TITLE_PROMPT")
        XCTAssertEqual(envelope.numKeepTokens, 320)
    }

    func testKeepsAtLeastOneHistoryMessageWhenWindowIsTooSmall() async {
        let orchestrator = PromptOrchestrator(promptTemplates: .testValue)
        let config = PromptOrchestratorConfig(
            contextBudgetTokens: 1,
            tokenizer: .init { _ in 10 }
        )
        let history = makeHistory([
            (.user, "first"),
            (.assistant, "second")
        ])

        let envelope = await orchestrator.makeEnvelope(
            mode: .text,
            language: "en",
            history: history,
            params: nil,
            config: config
        )

        XCTAssertEqual(envelope.history.count, 1)
        XCTAssertEqual(envelope.history.first?.content, "second")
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
