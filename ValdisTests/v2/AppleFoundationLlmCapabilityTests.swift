import FoundationModels
import XCTest
@testable import Valdis

final class AppleFoundationLlmCapabilityTests: XCTestCase {
    func testListModelsReflectsSystemAvailability() async throws {
        let capability = AppleFoundationLlmCapability(
            snapshot: ProviderSnapshot(
                id: UUID(),
                capability: .llm,
                kind: .apple,
                label: "Apple Foundation",
                baseURL: ""
            ),
            promptOrchestrator: PromptOrchestrator(promptTemplates: .testValue),
            promptConfig: PromptOrchestratorConfig(contextWindowTokens: 0),
            languageResolver: { "en" },
            dateProvider: { Date(timeIntervalSince1970: 0) },
            uuidProvider: { UUID(uuidString: "00000000-0000-0000-0000-000000000001")! },
            runtimeStore: ConversationRuntimeStore()
        )

        let request = LlmModelListRequest(requestID: UUID())

        switch SystemLanguageModel.default.availability {
        case .available:
            let models = try await capability.listModels(request)
            XCTAssertEqual(models, [ProviderDefaults.LLM.Apple.defaultModelID])
        case let .unavailable(reason):
            do {
                _ = try await capability.listModels(request)
                XCTFail("Expected capabilityUnavailable when availability is \(reason)")
            } catch let error as ProviderError {
                XCTAssertEqual(
                    error,
                    .capabilityUnavailable("Go to System Settings and enable Apple Intelligence.")
                )
            } catch {
                XCTFail("Unexpected error: \(error)")
            }
        }
    }

    func testCreateResponseFailsWithEmptyPrompt() async throws {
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
            promptOrchestrator: PromptOrchestrator(promptTemplates: .testValue),
            promptConfig: PromptOrchestratorConfig(contextWindowTokens: 0),
            languageResolver: { "en" },
            dateProvider: { fixedDate },
            uuidProvider: { UUID(uuidString: "00000000-0000-0000-0000-000000000001")! },
            runtimeStore: ConversationRuntimeStore()
        )

        let conversationID = UUID()
        let responseID = UUID()
        let request = LlmInferenceRequest(
            conversationID: conversationID,
            responseID: responseID,
            requestID: UUID(),
            replyToMessageID: nil,
            modelID: ProviderDefaults.LLM.Apple.defaultModelID,
            history: []
        )

        let result = try await capability.createResponse(request)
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

    func testCancelResponseBeforeStartReturnsCancelled() async throws {
        let fixedDate = Date(timeIntervalSince1970: 0)
        let capability = AppleFoundationLlmCapability(
            snapshot: ProviderSnapshot(
                id: UUID(),
                capability: .llm,
                kind: .apple,
                label: "Apple Foundation",
                baseURL: ""
            ),
            promptOrchestrator: PromptOrchestrator(promptTemplates: .testValue),
            promptConfig: PromptOrchestratorConfig(contextWindowTokens: 0),
            languageResolver: { "en" },
            dateProvider: { fixedDate },
            uuidProvider: { UUID(uuidString: "00000000-0000-0000-0000-000000000001")! },
            runtimeStore: ConversationRuntimeStore()
        )

        let conversationID = UUID()
        let responseID = UUID()
        try await capability.cancelResponse(
            LlmResponseCancellation(
                conversationID: conversationID,
                responseID: responseID
            )
        )

        let request = LlmInferenceRequest(
            conversationID: conversationID,
            responseID: responseID,
            requestID: UUID(),
            replyToMessageID: nil,
            modelID: ProviderDefaults.LLM.Apple.defaultModelID,
            history: []
        )

        let result = try await capability.createResponse(request)
        guard case let .cancelled(payload) = result else {
            XCTFail("Expected cancelled result, got \(result)")
            return
        }

        XCTAssertEqual(payload.conversationID, conversationID)
        XCTAssertEqual(payload.responseID, responseID)
        XCTAssertEqual(payload.updatedAt, fixedDate)
    }

    func testPromptHistoryReuseSendsOnlyLatestUserMessage() {
        let envelope = PromptEnvelope(
            mode: .text,
            language: .appPreferred,
            history: [
                PromptChunk(role: .user, content: "First"),
                PromptChunk(role: .assistant, content: "Reply"),
                PromptChunk(role: .user, content: "Second")
            ]
        )

        let reusedHistory = AppleFoundationLlmCapability.promptHistory(
            from: envelope
        )
        XCTAssertEqual(
            reusedHistory,
            [PromptChunk(role: .user, content: "Second")]
        )
        XCTAssertEqual(
            AppleFoundationLlmCapability.makePromptText(history: reusedHistory),
            "Second"
        )

        let freshHistory = AppleFoundationLlmCapability.promptHistory(
            from: envelope
        )
        XCTAssertEqual(freshHistory, reusedHistory)
    }
}
