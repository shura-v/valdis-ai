import FoundationModels
import XCTest
@testable import Valdis

@available(iOS 26, macOS 26, *)
final class AppleFoundationLlmCapabilityTests: XCTestCase {
    func testListModelsReflectsSystemAvailability() async throws {
        let runtimeStore = ConversationRuntimeStore()
        let capability = AppleFoundationLlmCapability(
            snapshot: ProviderSnapshot(
                id: UUID(),
                capability: .llm,
                kind: .apple,
                label: "Apple Foundation",
                baseURL: ""
            ),
            languageResolver: { "en" },
            dateProvider: { Date(timeIntervalSince1970: 0) },
            runtimeStore: runtimeStore
        )

        let request = LlmModelListRequest(requestID: UUID())

        switch SystemLanguageModel.default.availability {
        case .available:
            let models = try await capability.listModels(request)
            XCTAssertEqual(models.map(\.id), [ProviderDefaults.LLM.Apple.defaultModelID])
        case let .unavailable(reason):
            do {
                _ = try await capability.listModels(request)
                XCTFail("Expected capabilityUnavailable when availability is \(reason)")
            } catch let error as ProviderError {
                XCTAssertEqual(
                    error,
                    .capabilityUnavailable(ProviderDefaults.LLM.Apple.unavailableErrorMessage)
                )
            } catch {
                XCTFail("Unexpected error: \(error)")
            }
        }
    }

    func testSendTurnFailsWithEmptyPrompt() async throws {
        try requireAppleIntelligence()

        let fixedDate = Date(timeIntervalSince1970: 0)
        let snapshot = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .apple,
            label: "Apple Foundation",
            baseURL: ""
        )
        let capability = AppleFoundationLlmCapability(
            snapshot: snapshot,
            languageResolver: { "en" },
            dateProvider: { fixedDate },
            runtimeStore: ConversationRuntimeStore()
        )

        let conversationID = UUID()
        try await capability.ensureSession(
            conversationID: conversationID,
            instructions: ["instr"],
            history: [],
            tools: []
        )

        let responseID = UUID()
        let result = try await capability.sendTurn(conversationID: conversationID, responseID: responseID, userText: "  ")
        guard case let .failed(payload) = result else {
            XCTFail("Expected failed result, got \(result)")
            return
        }

        XCTAssertEqual(payload.conversationID, conversationID)
        XCTAssertEqual(payload.responseID, responseID)
        XCTAssertEqual(payload.error.message, "Empty prompt")
        XCTAssertEqual(
            payload.error.details,
            [
                "providerKind": snapshot.kind.rawValue,
                "connectionType": snapshot.connectionType.rawValue
            ]
        )
        XCTAssertEqual(payload.updatedAt, fixedDate)
    }

    func testSendTurnCompletes() async throws {
        try requireAppleIntelligence()

        let fixedDate = Date(timeIntervalSince1970: 0)
        let capability = AppleFoundationLlmCapability(
            snapshot: ProviderSnapshot(
                id: UUID(),
                capability: .llm,
                kind: .apple,
                label: "Apple Foundation",
                baseURL: ""
            ),
            languageResolver: { "en" },
            dateProvider: { fixedDate },
            runtimeStore: ConversationRuntimeStore()
        )

        let conversationID = UUID()
        try await capability.ensureSession(
            conversationID: conversationID,
            instructions: ["instr"],
            history: [],
            tools: []
        )

        let responseID = UUID()
        let result = try await capability.sendTurn(conversationID: conversationID, responseID: responseID, userText: "Hi")
        guard case let .completed(_, completion) = result else {
            XCTFail("Expected completed result, got \(result)")
            return
        }

        XCTAssertEqual(completion.conversationID, conversationID)
        XCTAssertEqual(completion.responseID, responseID)
        XCTAssertEqual(completion.updatedAt, fixedDate)
    }

    func testEnsureSessionStoresInstructionsAndHistory() async throws {
        try requireAppleIntelligence()

        let conversationID = UUID()
        let runtimeStore = ConversationRuntimeStore()
        let capability = AppleFoundationLlmCapability(
            snapshot: ProviderSnapshot(
                id: UUID(),
                capability: .llm,
                kind: .apple,
                label: "Apple Foundation",
                baseURL: ""
            ),
            languageResolver: { "en" },
            dateProvider: { Date(timeIntervalSince1970: 0) },
            runtimeStore: runtimeStore
        )

        let instructions = ["SYS", "SUMMARY0"]
        let history = [
            PromptChunk(role: .assistant, content: "Hi"),
            PromptChunk(role: .user, content: "You?")
        ]
        try await capability.ensureSession(
            conversationID: conversationID,
            instructions: instructions,
            history: history,
            tools: [ToolDefinitionCatalog.location.definition(enabled: true)]
        )

        let stored = await runtimeStore.existingConversationSession(
            for: conversationID
        )
        guard let box = stored as? AppleStatefulSessionBox else {
            XCTFail("Expected AppleStatefulSessionBox")
            return
        }
        let parsed = AppleTranscriptUtils().extract(
            transcript: box.session.transcript,
            dropLastUser: false
        )
        XCTAssertEqual(parsed.instructions, instructions)
        XCTAssertEqual(parsed.history, history)
        guard case let .instructions(instructionEntry) = box.session.transcript[0] else {
            XCTFail("Expected first transcript entry to be instructions")
            return
        }
        XCTAssertEqual(AppleTranscriptUtils().segmentsText(instructionEntry.segments), "SYS")
    }

    func testEnsureSessionSynthesizesInstructionsEntryForToolsWithoutSystemPrompt() async throws {
        try requireAppleIntelligence()

        let conversationID = UUID()
        let runtimeStore = ConversationRuntimeStore()
        let capability = AppleFoundationLlmCapability(
            snapshot: ProviderSnapshot(
                id: UUID(),
                capability: .llm,
                kind: .apple,
                label: "Apple Foundation",
                baseURL: ""
            ),
            languageResolver: { "en" },
            dateProvider: { Date(timeIntervalSince1970: 0) },
            runtimeStore: runtimeStore
        )

        try await capability.ensureSession(
            conversationID: conversationID,
            instructions: [],
            history: [PromptChunk(role: .user, content: "Hi")],
            tools: [ToolDefinitionCatalog.location.definition(enabled: true)]
        )

        let stored = await runtimeStore.existingConversationSession(
            for: conversationID
        )
        guard let box = stored as? AppleStatefulSessionBox else {
            XCTFail("Expected AppleStatefulSessionBox")
            return
        }
        guard case let .instructions(instructionEntry) = box.session.transcript[0] else {
            XCTFail("Expected tools to synthesize an instructions entry")
            return
        }
        XCTAssertTrue(AppleTranscriptUtils().segmentsText(instructionEntry.segments).isEmpty)
        guard case let .prompt(promptEntry) = box.session.transcript[1] else {
            XCTFail("Expected user prompt after synthesized instructions entry")
            return
        }
        XCTAssertEqual(AppleTranscriptUtils().segmentsText(promptEntry.segments), "Hi")
    }

    func testPromptHistoryPassesThroughEnvelope() {
        let envelope = PromptEnvelope(
            mode: .text,
            language: .appPreferred,
            history: [
                PromptChunk(role: .user, content: "OnlyUser")
            ]
        )

        XCTAssertEqual(
            envelope.history,
            [PromptChunk(role: .user, content: "OnlyUser")]
        )
    }

    private func requireAppleIntelligence(
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws {
        if case let .unavailable(reason) = SystemLanguageModel.default.availability {
            throw XCTSkip("Apple Intelligence unavailable: \(reason)", file: file, line: line)
        }
    }
}
