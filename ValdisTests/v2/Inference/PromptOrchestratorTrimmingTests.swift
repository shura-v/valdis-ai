import XCTest
@testable import Valdis
import FoundationModels

@available(iOS 26, macOS 26, *)
final class PromptOrchestratorTrimmingTests: XCTestCase {
    func testSummarizerTrimmingKeepsLastTurnAndDropsTrailingPrompt() async {
        let orchestrator = PromptOrchestrator(promptTemplates: .testValue)
        let config = PromptOrchestratorConfig(
            maxPromptTokens: 4,
            tokenizer: .init { _ in 1 } // force token = 1 per chunk for deterministic trimming
        )

        let systemPrompts = [
            PromptChunk(role: .system, content: "SYS")
        ]
        // 5 history chunks => 5 tokens, plus system (1), summarizer prompt (1) => total 7.
        // With maxPromptTokens=4, we keep only the last two history chunks + trailing prompt,
        // then transcript builder will drop the trailing prompt.
        let history = [
            PromptChunk(role: .user, content: "u1"),
            PromptChunk(role: .assistant, content: "a1"),
            PromptChunk(role: .user, content: "u2"),
            PromptChunk(role: .assistant, content: "a2"),
            PromptChunk(role: .user, content: "u3")
        ]
        let trailingPrompt = PromptChunk(
            role: .user,
            content: SummarizerPrompt.text
        )

        let trimmed = await orchestrator.trimHistoryByTokens(
            systemPrompts: systemPrompts,
            history: history,
            trailingPrompt: trailingPrompt,
            params: nil,
            config: config
        )

        // trailing prompt is still present here; transcript builder will drop it later.
        XCTAssertEqual(
            trimmed,
            [
                PromptChunk(role: .assistant, content: "a2"),
                PromptChunk(role: .user, content: "u3"),
                trailingPrompt
            ]
        )

        // Now build transcript and ensure summarizer prompt is removed but last turn remains.
        let transcript = AppleTranscriptUtils().transcript(
            systemPrompts: systemPrompts,
            history: trimmed,
            dropLastHistoryEntry: true
        )
        let entries: [(role: String, text: String)]?
        entries = try? transcriptEntries(transcript)
        XCTAssertEqual(
            entries?.map(\.role),
            ["instructions", "response", "user"]
        )
        XCTAssertEqual(
            entries?.map(\.text),
            ["SYS", "a2", "u3"]
        )
    }
}

@available(iOS 26, macOS 26, *)
private func transcriptEntries(_ transcript: FoundationModels.Transcript?) throws -> [(role: String, text: String)] {
    guard let transcript else { return [] }
    let data = try JSONEncoder().encode(transcript)
    let object = try XCTUnwrap(
        JSONSerialization.jsonObject(with: data) as? [String: Any]
    )
    let transcriptContainer = try XCTUnwrap(object["transcript"] as? [String: Any])
    let entries = try XCTUnwrap(transcriptContainer["entries"] as? [[String: Any]])
    var result: [(role: String, text: String)] = []
    for entry in entries {
        guard
            let role = entry["role"] as? String,
            let contents = entry["contents"] as? [[String: Any]],
            let text = contents.first?["text"] as? String
        else { continue }
        result.append((role: role, text: text))
    }
    return result
}
