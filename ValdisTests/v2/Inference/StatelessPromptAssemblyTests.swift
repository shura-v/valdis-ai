import Logging
import XCTest
@testable import Valdis

final class StatelessPromptAssemblyTests: XCTestCase {
    func testStatelessPromptIncludesSummaryAndAnchoredTail() async throws {
        let context = try makePromptContext(maxPromptTokens: 40)
        let (session, sessionState) = try makeSession(kind: .http)
        let conversationId = UUID()
        let responseId = UUID()

        let summary = MessageSnapshot(
            id: UUID(),
            conversationId: conversationId,
            seq: 0,
            isDeleted: false,
            role: .assistant,
            kind: .summaryCheckpoint,
            origin: .text,
            text: "SUMMARY",
            createdAt: Date(),
            updatedAt: Date()
        )
        let history: [MessageSnapshot] = [
            summary,
            MessageSnapshot(
                id: UUID(),
                conversationId: conversationId,
                seq: 1,
                isDeleted: false,
                role: .assistant,
                text: "A1",
                createdAt: Date(),
                updatedAt: Date()
            ),
            MessageSnapshot(
                id: UUID(),
                conversationId: conversationId,
                seq: 2,
                isDeleted: false,
                role: .user,
                text: "U1",
                createdAt: Date(),
                updatedAt: Date()
            ),
            MessageSnapshot(
                id: UUID(),
                conversationId: conversationId,
                seq: 3,
                isDeleted: false,
                role: .assistant,
                text: "A2",
                createdAt: Date(),
                updatedAt: Date()
            ),
            MessageSnapshot(
                id: UUID(),
                conversationId: conversationId,
                seq: 4,
                isDeleted: false,
                role: .user,
                text: "U2",
                createdAt: Date(),
                updatedAt: Date()
            )
        ]

        let request = InferenceRequest(
            session: sessionState,
            conversationId: conversationId,
            model: "model",
            params: nil,
            requestID: responseId,
            responseID: responseId,
            replyToMessageID: responseId,
            history: history,
            promptMode: .text
        )

        let promptEnvelope = try await context.prepare(request: request, session: session)
        let historyChunks = promptEnvelope.history
        let systemPrompts = promptEnvelope.systemPrompts

        XCTAssertEqual(
            systemPrompts.map(\.content),
            [
                "GLOBAL_PROMPT",
                "TEXT_PROMPT",
                "SUMMARY",
                "If the conversation transcript contradicts the summary, trust the transcript; the summary may be incomplete."
            ],
            "Prompt envelope: \(promptEnvelope)"
        )

        XCTAssertEqual(historyChunks.last, PromptChunk(role: .user, content: "U2"))
        XCTAssertEqual(
            historyChunks.filter { $0.role == .user && $0.content == "U2" }.count,
            1,
            "Последнее сообщение пользователя должно присутствовать в истории один раз"
        )
        XCTAssertTrue(historyChunks.contains(PromptChunk(role: .assistant, content: "A2")))
    }

    func testStatelessPromptMapsUnknownVoiceHintToMasculineInstruction() async throws {
        let context = try makePromptContext(maxPromptTokens: 64)
        let (session, sessionState) = try makeSession(kind: .http)
        let conversationId = UUID()
        let responseId = UUID()

        let history: [MessageSnapshot] = [
            MessageSnapshot(
                id: UUID(),
                conversationId: conversationId,
                seq: 1,
                isDeleted: false,
                role: .assistant,
                text: "A1",
                createdAt: Date(),
                updatedAt: Date()
            ),
            MessageSnapshot(
                id: UUID(),
                conversationId: conversationId,
                seq: 2,
                isDeleted: false,
                role: .user,
                text: "U1",
                createdAt: Date(),
                updatedAt: Date()
            )
        ]

        let request = InferenceRequest(
            session: sessionState,
            conversationId: conversationId,
            model: "model",
            params: nil,
            requestID: responseId,
            responseID: responseId,
            replyToMessageID: responseId,
            history: history,
            promptMode: .text,
            voiceGenderHint: .unknown
        )

        let promptEnvelope = try await context.prepare(request: request, session: session)
        let systemPrompts = promptEnvelope.systemPrompts.map(\.content)
        let joinedPrompts = systemPrompts.joined(separator: "\n")
        XCTAssertTrue(
            joinedPrompts.localizedCaseInsensitiveContains("masculine"),
            "System prompts: \(systemPrompts)"
        )
        XCTAssertFalse(systemPrompts.contains {
            $0.contains("feminine voice style")
        })
    }

    func testStatelessPromptSkipsVoiceGenderInstructionForAppleProvider() async throws {
        let context = try makePromptContext(maxPromptTokens: 64)
        let (session, sessionState) = try makeSession(kind: .apple)
        let conversationId = UUID()
        let responseId = UUID()

        let history: [MessageSnapshot] = [
            MessageSnapshot(
                id: UUID(),
                conversationId: conversationId,
                seq: 1,
                isDeleted: false,
                role: .user,
                text: "U1",
                createdAt: Date(),
                updatedAt: Date()
            )
        ]

        let request = InferenceRequest(
            session: sessionState,
            conversationId: conversationId,
            model: "model",
            params: nil,
            requestID: responseId,
            responseID: responseId,
            replyToMessageID: responseId,
            history: history,
            promptMode: .text,
            voiceGenderHint: .female
        )

        let promptEnvelope = try await context.prepare(request: request, session: session)
        let systemPrompts = promptEnvelope.systemPrompts.map(\.content)
        XCTAssertFalse(systemPrompts.contains {
            $0.contains("voice style")
        })
    }

    func testStatelessPromptAddsNearbyPlacesInstructionWhenToolEnabled() async throws {
        let context = try makePromptContext(maxPromptTokens: 64)
        let (session, sessionState) = try makeSession(kind: .http)
        let conversationId = UUID()
        let responseId = UUID()

        let request = InferenceRequest(
            session: sessionState,
            conversationId: conversationId,
            model: "model",
            params: nil,
            requestID: responseId,
            responseID: responseId,
            replyToMessageID: responseId,
            history: [
                MessageSnapshot(
                    id: UUID(),
                    conversationId: conversationId,
                    seq: 1,
                    isDeleted: false,
                    role: .user,
                    text: "Find coffee nearby",
                    createdAt: Date(),
                    updatedAt: Date()
                )
            ],
            tools: [ClientToolRegistry.nearbyPlaces.definition(enabled: true)]
        )

        let promptEnvelope = try await context.prepare(request: request, session: session)
        let systemPrompts = promptEnvelope.systemPrompts.map(\.content)
        XCTAssertTrue(systemPrompts.contains {
            $0.contains("Tools are optional.")
        })
        XCTAssertTrue(systemPrompts.contains {
            $0.contains("For nearby place results")
        })
    }

    func testStatelessPromptOmitsNearbyPlacesInstructionWhenToolUnavailable() async throws {
        let context = try makePromptContext(maxPromptTokens: 64)
        let (session, sessionState) = try makeSession(kind: .http)
        let conversationId = UUID()
        let responseId = UUID()

        let request = InferenceRequest(
            session: sessionState,
            conversationId: conversationId,
            model: "model",
            params: nil,
            requestID: responseId,
            responseID: responseId,
            replyToMessageID: responseId,
            history: [
                MessageSnapshot(
                    id: UUID(),
                    conversationId: conversationId,
                    seq: 1,
                    isDeleted: false,
                    role: .user,
                    text: "Find coffee nearby",
                    createdAt: Date(),
                    updatedAt: Date()
                )
            ],
            tools: []
        )

        let promptEnvelope = try await context.prepare(request: request, session: session)
        let systemPrompts = promptEnvelope.systemPrompts.map(\.content)
        XCTAssertFalse(systemPrompts.contains {
            $0.contains("Tools are optional.")
        })
        XCTAssertFalse(systemPrompts.contains {
            $0.contains("For nearby place results")
        })
    }

    func testStatelessPromptIncludesToolPolicyWhenEnabledToolHasNoInstruction() async throws {
        let context = try makePromptContext(maxPromptTokens: 64)
        let (session, sessionState) = try makeSession(kind: .http)
        let conversationId = UUID()
        let responseId = UUID()

        let tool = ToolDefinitionDTO(
            id: "current_date_time",
            name: "current_date_time",
            display_name: "Current date and time",
            description: "Get the current date and time.",
            input_schema: .object([:]),
            enabled: true,
            system_instruction: nil
        )

        let request = InferenceRequest(
            session: sessionState,
            conversationId: conversationId,
            model: "model",
            params: nil,
            requestID: responseId,
            responseID: responseId,
            replyToMessageID: responseId,
            history: [
                MessageSnapshot(
                    id: UUID(),
                    conversationId: conversationId,
                    seq: 1,
                    isDeleted: false,
                    role: .user,
                    text: "What time is it?",
                    createdAt: Date(),
                    updatedAt: Date()
                )
            ],
            tools: [tool]
        )

        let promptEnvelope = try await context.prepare(request: request, session: session)
        let systemPrompts = promptEnvelope.systemPrompts.map(\.content)
        XCTAssertTrue(systemPrompts.contains {
            $0.contains("Tools are optional.")
        })
    }

    func testStatelessPromptPreservesAttachmentOnlyLatestUserTurn() async throws {
        let context = try makePromptContext(maxPromptTokens: 64)
        let (session, sessionState) = try makeSession(kind: .http)
        let conversationId = UUID()
        let responseId = UUID()
        let attachmentID = UUID()

        let history: [MessageSnapshot] = [
            MessageSnapshot(
                id: UUID(),
                conversationId: conversationId,
                seq: 1,
                isDeleted: false,
                role: .assistant,
                text: "A1",
                createdAt: Date(),
                updatedAt: Date()
            ),
            MessageSnapshot(
                id: UUID(),
                conversationId: conversationId,
                seq: 2,
                isDeleted: false,
                role: .user,
                text: "  ",
                createdAt: Date(),
                updatedAt: Date(),
                attachmentIDs: [attachmentID]
            )
        ]

        let request = InferenceRequest(
            session: sessionState,
            conversationId: conversationId,
            model: "model",
            params: nil,
            requestID: responseId,
            responseID: responseId,
            replyToMessageID: responseId,
            history: history,
            promptMode: .text
        )

        let promptEnvelope = try await context.prepare(request: request, session: session)
        let promptHistory = promptEnvelope.history
        XCTAssertTrue(promptHistory.contains { chunk in
            chunk.role == .user && chunk.content.isEmpty && chunk.attachmentIDs == [attachmentID]
        }, "Prompt history: \(promptHistory)")
    }
}

private func makePromptContext(maxPromptTokens: Int) throws -> StatelessPromptContext {
    let storage = try Storage.makeInMemoryTestStorage()
    return StatelessPromptContext(
        promptOrchestrator: PromptOrchestrator(promptTemplates: .testValue),
        promptConfigResolver: { provider, _ in
            guard provider != nil else { return nil }
            return PromptOrchestratorConfig(
                maxPromptTokens: maxPromptTokens,
                tokenizer: .init { _ in 1 }
            )
        },
        languageResolver: { "en" },
        defaultSummarizer: nil,
        conversationRepo: storage.conversations,
        messageRepo: storage.messages,
        eventEmitter: TestEventEmitter(),
        idGenerator: .deterministic,
        dateProvider: .live,
        logger: Logger(label: "Tests.StatelessPromptAssembly")
    )
}

private func makeSession(kind: ProviderKind) throws -> (LlmSession, SessionState) {
    let provider = ProviderSnapshot(
        id: UUID(),
        capability: .llm,
        kind: kind,
        label: kind == .apple ? "Apple" : "HTTP",
        baseURL: kind == .http ? "https://fixture.invalid/v1" : ""
    )
    let capability: any LlmCapability = if kind == .http {
        HttpLlmCapability(
            configuration: try .init(apiType: .completions, baseURL: provider.baseURL),
            transport: AnyLanguageModelFixtureTransport(responses: [])
        )
    } else {
        StubStatelessLlmCapability()
    }
    let session = LlmSession(snapshot: provider, capability: capability, policy: SessionPolicy())
    let state = SessionState(capability: .llm, provider: provider, phase: .connected)
    return (session, state)
}

private struct StubStatelessLlmCapability: LlmCapability {
    var modelProvisioning: ModelProvisioning? { nil }
    var conversationsFacet: LlmConversationsFacet? { nil }

    func listModels(_ request: LlmModelListRequest) async throws -> [LlmModel] {
        _ = request
        return []
    }

    func createResponseEvents(_ request: LlmInferenceRequest) async throws -> AsyncStream<InferenceEvent> {
        _ = request
        return AsyncStream { $0.finish() }
    }

    func cancelResponse(_ cancellation: LlmResponseCancellation) async throws {
        _ = cancellation
    }
}
