import FoundationModels
import XCTest
@testable import Valdis

final class AppleStatefulPromptAssemblerTests: XCTestCase {
    func testInitialSummaryBuildsTranscriptAndAddsSummaryToInstructions() async throws {
        let conversationId = UUID()
        let inferenceId = UUID()
        let runtimeStore = ConversationRuntimeStore()
        await runtimeStore.setActive(conversationId: conversationId, inferenceId: inferenceId)

        var capturedTranscript: Transcript?
        var capturedPrompt: String?
        let assembler = AppleStatefulPromptAssembler(
            runtimeStore: runtimeStore,
            promptOrchestrator: .init(promptTemplates: .testValue),
            promptConfigResolver: { _, _ in PromptOrchestratorConfig(contextWindowTokens: 1024) },
            languageResolver: { "en" },
            summarize: { transcript, prompt in
                capturedTranscript = transcript
                capturedPrompt = prompt
                return "SUMMARY0"
            }
        )

        let now = Date(timeIntervalSince1970: 0)
        let history: [MessageSnapshot] = [
            makeMessage(conversationId: conversationId, role: .user, text: "hi", seq: 0, date: now),
            makeMessage(conversationId: conversationId, role: .assistant, text: "hello", seq: 1, date: now),
            makeMessage(conversationId: conversationId, role: .user, text: "question", seq: 2, date: now)
        ]

        let request = InferenceRequest(
            session: SessionState(
                capability: .llm,
                provider: makeAppleProvider(),
                phase: .connected,
                failure: nil,
                inventory: [],
                supportedLanguages: nil
            ),
            conversationId: conversationId,
            model: "test",
            params: nil,
            history: history,
            promptMode: .text
        )

        let prompt = await assembler.assembleStatefulPrompt(
            for: request,
            mode: .text,
            inferenceId: inferenceId
        )

        XCTAssertNotNil(prompt)
        XCTAssertEqual(
            prompt?.instructions,
            ["GLOBAL_PROMPT", "TEXT_PROMPT", "SUMMARY0"]
        )
        XCTAssertEqual(prompt?.userText, "question")
        XCTAssertEqual(capturedPrompt, AppleStatefulPromptAssembler.summarizerPrompt)

        let entries = try transcriptEntries(capturedTranscript)
        XCTAssertEqual(
            entries.map(\.role),
            ["instructions", "instructions", "user", "response"]
        )
        XCTAssertEqual(entries.map(\.text), ["GLOBAL_PROMPT", "TEXT_PROMPT", "hi", "hello"])
    }

    func testInitialSummarySkippedWhenHistoryEmpty() async {
        let conversationId = UUID()
        let inferenceId = UUID()
        let runtimeStore = ConversationRuntimeStore()
        await runtimeStore.setActive(conversationId: conversationId, inferenceId: inferenceId)

        var summarizeCalls = 0
        let assembler = AppleStatefulPromptAssembler(
            runtimeStore: runtimeStore,
            promptOrchestrator: .init(promptTemplates: .testValue),
            promptConfigResolver: { _, _ in PromptOrchestratorConfig(contextWindowTokens: 1024) },
            languageResolver: { "en" },
            summarize: { _, _ in
                summarizeCalls += 1
                return "UNUSED"
            }
        )

        let now = Date(timeIntervalSince1970: 0)
        let history: [MessageSnapshot] = [
            makeMessage(conversationId: conversationId, role: .user, text: "only user", seq: 0, date: now)
        ]

        let request = InferenceRequest(
            session: SessionState(
                capability: .llm,
                provider: makeAppleProvider(),
                phase: .connected,
                failure: nil,
                inventory: [],
                supportedLanguages: nil
            ),
            conversationId: conversationId,
            model: "test",
            params: nil,
            history: history,
            promptMode: .text
        )

        let prompt = await assembler.assembleStatefulPrompt(
            for: request,
            mode: .text,
            inferenceId: inferenceId
        )

        XCTAssertNotNil(prompt)
        XCTAssertEqual(
            prompt?.instructions,
            ["GLOBAL_PROMPT", "TEXT_PROMPT"]
        )
        XCTAssertEqual(prompt?.userText, "only user")
        XCTAssertEqual(summarizeCalls, 0)
    }
}

private func makeMessage(
    conversationId: UUID,
    role: MessageRole,
    text: String,
    seq: Int,
    date: Date
) -> MessageSnapshot {
    MessageSnapshot(
        id: UUID(),
        conversationId: conversationId,
        seq: seq,
        isDeleted: false,
        role: role,
        origin: .text,
        text: text,
        createdAt: date,
        updatedAt: date
    )
}

private func makeAppleProvider() -> ProviderSnapshot {
    ProviderSnapshot(
        id: UUID(),
        capability: .llm,
        kind: .apple,
        label: "Apple",
        baseURL: ""
    )
}

private func transcriptEntries(_ transcript: Transcript?) throws -> [(role: String, text: String)] {
    guard let transcript else { return [] }
    let data = try JSONEncoder().encode(transcript)
    let object = try XCTUnwrap(
        JSONSerialization.jsonObject(with: data) as? [String: Any]
    )
    let transcriptContainer = try XCTUnwrap(object["transcript"] as? [String: Any])
    let entries = try XCTUnwrap(transcriptContainer["entries"] as? [[String: Any]])
    return entries.compactMap { entry in
        guard
            let role = entry["role"] as? String,
            let contents = entry["contents"] as? [[String: Any]],
            let text = contents.first?["text"] as? String
        else { return nil }
        return (role: role, text: text)
    }
}
