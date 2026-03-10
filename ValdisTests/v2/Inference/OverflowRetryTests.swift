import XCTest
@testable import Valdis
import FoundationModels
import Vapor
import Logging

@available(iOS 26, macOS 26, *)
final class OverflowRetryTests: XCTestCase {
    func testDropLastUserSkipsWhenHistoryEndsWithAssistant() async {
        let context = StatefulTranscriptContext(
            instructions: ["SYS"],
            history: [
                PromptChunk(role: .user, content: "u1"),
                PromptChunk(role: .assistant, content: "a1")
            ]
        )
        let utils = AppleTranscriptUtils()
        // dropLastUser=true but last chunk is assistant -> history should stay unchanged
        let parsed = utils.extract(
            transcript: try! makeTranscript(
                system: context.instructions ?? [],
                history: [
                    PromptChunk(role: .assistant, content: "a1")
                ]
            ),
            dropLastUser: true
        )
        XCTAssertEqual(parsed.history, [
            PromptChunk(role: .assistant, content: "a1")
        ])
    }
    func testInstructionsRebuiltWithBasePromptsOnOverflow() async {
        let promptOrchestrator = PromptOrchestrator(promptTemplates: .testValue)
        let resolver: @Sendable (ProviderSnapshot?, LLMParams?) -> PromptOrchestratorConfig? = { provider, _ in
            guard provider != nil else { return nil }
            return PromptOrchestratorConfig(
                maxPromptTokens: 8,
                tokenizer: .init { _ in 1 }
            )
        }

        let runner = InferenceRunner(
            conversationRepo: makeConversationRepo(),
            messageRepo: makeMessageRepo(),
            runtimeStore: ConversationRuntimeStore(),
            eventEmitter: NoopEventEmitter(),
            idGenerator: .deterministic,
            inferenceSessions: .noop,
            promptOrchestrator: promptOrchestrator,
            promptConfigResolver: resolver,
            languageResolver: { "en" },
            statefulPromptAssembler: StatefulPromptAssemblerPassthrough()
        )

        let provider = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .apple,
            label: "Apple",
            baseURL: ""
        )
        let sessionState = SessionState(
            capability: .llm,
            provider: provider,
            phase: .connected,
            failure: nil
        )
        let request = InferenceRequest(
            session: sessionState,
            conversationId: UUID(),
            model: "model",
            params: nil
        )

        let systemPrompts = await runner.makeSystemPrompts(
            request: request,
            provider: provider,
            mode: .text,
            params: nil
        )
        XCTAssertEqual(systemPrompts, [
            PromptChunk(role: .system, content: "GLOBAL_PROMPT"),
            PromptChunk(role: .system, content: "APPLE_TEXT_PROMPT")
        ])

        let instructions = await runner.makeInstructions(
            systemPrompts: systemPrompts ?? [],
            summaryText: "SUMMARY_NEW"
        )
        XCTAssertEqual(
            instructions,
            [
                "GLOBAL_PROMPT",
                "APPLE_TEXT_PROMPT",
                "SUMMARY_NEW",
                "If the conversation transcript contradicts the summary, trust the transcript; the summary may be incomplete."
            ]
        )
    }

    func testOverflowFailFastWhenConfigMissing() async {
        let promptOrchestrator = PromptOrchestrator(promptTemplates: .testValue)
        let resolver: @Sendable (ProviderSnapshot?, LLMParams?) -> PromptOrchestratorConfig? = { _, _ in nil }
        let runner = InferenceRunner(
            conversationRepo: makeConversationRepo(),
            messageRepo: makeMessageRepo(),
            runtimeStore: ConversationRuntimeStore(),
            eventEmitter: NoopEventEmitter(),
            idGenerator: .deterministic,
            inferenceSessions: .noop,
            promptOrchestrator: promptOrchestrator,
            promptConfigResolver: resolver,
            languageResolver: { "en" },
            statefulPromptAssembler: StatefulPromptAssemblerPassthrough()
        )

        let provider = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .apple,
            label: "Apple",
            baseURL: ""
        )
        let sessionState = SessionState(
            capability: .llm,
            provider: provider,
            phase: .connected,
            failure: nil
        )
        let request = InferenceRequest(
            session: sessionState,
            conversationId: UUID(),
            model: "model",
            params: nil
        )

        let systemPrompts = await runner.makeSystemPrompts(
            request: request,
            provider: provider,
            mode: .text,
            params: nil
        )
        XCTAssertNil(systemPrompts)
    }

    func testPersistSummaryCheckpointStoresAndEmits() async throws {
        let storage = try Storage.makeInMemoryTestStorage()
        let conversationRepo = storage.conversations
        let messageRepo = storage.messages
        let emitter = CapturingEventEmitter()
        let timestamp = Date(timeIntervalSince1970: 123)

        let runner = InferenceRunner(
            conversationRepo: conversationRepo,
            messageRepo: messageRepo,
            runtimeStore: ConversationRuntimeStore(),
            eventEmitter: emitter,
            idGenerator: .deterministic,
            dateProvider: DateProvider(now: { timestamp }),
            promptOrchestrator: PromptOrchestrator(promptTemplates: .testValue),
            promptConfigResolver: { provider, _ in
                guard provider != nil else { return nil }
                return PromptOrchestratorConfig(
                    maxPromptTokens: 8,
                    tokenizer: .init { _ in 1 }
                )
            },
            languageResolver: { "en" },
            statefulPromptAssembler: StatefulPromptAssemblerPassthrough()
        )

        let conversationId = UUID()
        try await conversationRepo.create(
            id: conversationId,
            createdAt: timestamp,
            state: .idle
        )

        await runner.persistSummaryCheckpoint(
            conversationId: conversationId,
            text: "  SUMMARY  "
        )

        let stored = try await messageRepo.latestMessages(
            conversationId: conversationId,
            limit: 1
        ).first
        XCTAssertEqual(stored?.kind, .summaryCheckpoint)
        XCTAssertEqual(stored?.role, .assistant)
        XCTAssertEqual(stored?.text, "SUMMARY")
        XCTAssertEqual(stored?.createdAt, timestamp)

        let emitted = await emitter.createdMessages().first
        XCTAssertEqual(emitted?.kind, .summaryCheckpoint)
        XCTAssertEqual(emitted?.text, "SUMMARY")
    }

    func testOverflowUsesLiveContextWithoutFallback() async throws {
        let conversationId = UUID()
        let inferenceId = UUID()
        let responseId = UUID()
        let runtimeStore = ConversationRuntimeStore()
        await runtimeStore.setActive(conversationId: conversationId, inferenceId: inferenceId)

        let promptOrchestrator = PromptOrchestrator(promptTemplates: .testValue)
        let promptConfigResolver: @Sendable (_ provider: ProviderSnapshot?, _ params: LLMParams?) -> PromptOrchestratorConfig? = { provider, _ in
            guard provider != nil else { return nil }
            return PromptOrchestratorConfig(maxPromptTokens: 1024)
        }
        let transcriptCapture = TranscriptCapture()
        let summarizer = TestLlmSummarizer { request, envelope in
            XCTAssertTrue(request.tools.isEmpty)
            guard let transcript = AppleTranscriptUtils().transcript(
                systemPrompts: envelope.systemPrompts,
                history: envelope.history,
                dropLastHistoryEntry: true
            ) else {
                return "SUMMARY_LIVE"
            }
            await transcriptCapture.record(transcript)
            return "SUMMARY_LIVE"
        }

        let capability = FakeOverflowCapability(
            context: StatefulTranscriptContext(
                instructions: ["CTX_SYS"],
                history: [
                    PromptChunk(role: .user, content: "u1"),
                    PromptChunk(role: .assistant, content: "a1"),
                    PromptChunk(role: .user, content: "u2")
                ]
            ),
            failContext: false,
            transcriptCapture: transcriptCapture
        )
        let provider = makeAppleProvider()
        let sessionPolicy = SessionPolicy()
        let llmSession = LlmSession(
            snapshot: provider,
            capability: capability,
            policy: sessionPolicy,
            logger: Logger(label: "Test.LlmSession")
        )

        let sessionState = SessionState(
            capability: .llm,
            provider: provider,
            phase: .connected,
            failure: nil,
            inventory: [],
            supportedLanguages: nil
        )

        let inferenceSessions = InferenceSessionsClient(
            current: { _ in sessionState },
            observeStream: { _, _ in AsyncStream { $0.finish() } },
            withSession: { capabilityValue, body in
                guard capabilityValue == .llm else {
                    throw InferenceSessionsError.unsupportedCapability(capabilityValue)
                }
                try await body(llmSession, sessionState)
            },
            runInference: { _ in throw InferenceSessionsError.sessionUnavailable(.llm) },
            resumeInference: { _ in throw InferenceSessionsError.sessionUnavailable(.llm) },
            cancelInference: { _ in }
        )

        let runner = InferenceRunner(
            conversationRepo: makeConversationRepo(),
            messageRepo: makeMessageRepo(),
            runtimeStore: runtimeStore,
            eventEmitter: NoopEventEmitter(),
            idGenerator: .deterministic,
            inferenceSessions: inferenceSessions,
            promptOrchestrator: promptOrchestrator,
            promptConfigResolver: promptConfigResolver,
            languageResolver: { "en" },
            statefulPromptAssembler: StatefulPromptAssemblerPassthrough(),
            defaultSummarizer: summarizer
        )

        let now = Date(timeIntervalSince1970: 0)
        let history: [MessageSnapshot] = [
            MessageSnapshot(
                id: UUID(),
                conversationId: conversationId,
                seq: 0,
                isDeleted: false,
                role: .user,
                text: "u1",
                createdAt: now,
                updatedAt: now
            ),
            MessageSnapshot(
                id: UUID(),
                conversationId: conversationId,
                seq: 1,
                isDeleted: false,
                role: .assistant,
                text: "a1",
                createdAt: now.addingTimeInterval(1),
                updatedAt: now.addingTimeInterval(1)
            ),
            MessageSnapshot(
                id: UUID(),
                conversationId: conversationId,
                seq: 2,
                isDeleted: false,
                role: .user,
                text: "u2",
                createdAt: now.addingTimeInterval(2),
                updatedAt: now.addingTimeInterval(2)
            )
        ]

        let request = InferenceRequest(
            session: sessionState,
            conversationId: conversationId,
            model: "test",
            params: nil,
            responseID: responseId,
            history: history,
            promptMode: .text,
            tools: [
                ToolDefinitionDTO(
                    id: "location",
                    name: "location",
                    display_name: "Location",
                    description: "Returns the user's current location.",
                    input_schema: .object([
                        "type": .string("object"),
                        "properties": .object([:]),
                        "additionalProperties": .bool(false)
                    ]),
                    enabled: true
                )
            ]
        )

        let result = await runner.handleAppleOverflow(
            request: request,
            responseId: responseId,
            inferenceId: inferenceId
        )

        XCTAssertNotNil(result)

        let transcripts = await transcriptCapture.values()
        XCTAssertEqual(transcripts.count, 1)
        let entries = try transcriptEntries(transcripts.first)
        XCTAssertEqual(entries.map(\.role), ["instructions", "user", "response", "user"])
        XCTAssertEqual(entries.map(\.text), ["CTX_SYS", "u1", "a1", SummarizerPrompt.text])

        let ensured = capability.ensureInstructions()
        XCTAssertEqual(
            ensured,
            [
                "GLOBAL_PROMPT",
                "APPLE_TEXT_PROMPT",
                "SUMMARY_LIVE",
                "If the conversation transcript contradicts the summary, trust the transcript; the summary may be incomplete."
            ]
        )
    }

    func testOverflowSeedsTranscriptHistory() async throws {
        let conversationId = UUID()
        let inferenceId = UUID()
        let responseId = UUID()
        let runtimeStore = ConversationRuntimeStore()
        await runtimeStore.setActive(conversationId: conversationId, inferenceId: inferenceId)

        let promptOrchestrator = PromptOrchestrator(promptTemplates: .testValue)
        let promptConfigResolver: @Sendable (_ provider: ProviderSnapshot?, _ params: LLMParams?) -> PromptOrchestratorConfig? = { provider, _ in
            guard provider != nil else { return nil }
            return PromptOrchestratorConfig(
                maxPromptTokens: 40,
                tokenizer: .init { _ in 1 }
            )
        }
        let capability = FakeOverflowCapability(
            context: StatefulTranscriptContext(
                instructions: ["CTX_SYS"],
                history: [
                    PromptChunk(role: .user, content: "u1"),
                    PromptChunk(role: .assistant, content: "a1"),
                    PromptChunk(role: .user, content: "u2")
                ]
            ),
            failContext: false
        )
        let inferenceSessions = InferenceSessionsClient(
            current: { _ in nil },
            observeStream: { _, _ in AsyncStream { $0.finish() } },
            withSession: { _, body in
                let session = LlmSession(
                    snapshot: makeAppleProvider(),
                    capability: capability,
                    policy: SessionPolicy()
                )
                let state = SessionState(
                    capability: .llm,
                    provider: makeAppleProvider(),
                    phase: .connected
                )
                try await body(session, state)
            },
            runInference: { _ in throw InferenceSessionsError.sessionUnavailable(.llm) },
            resumeInference: { _ in throw InferenceSessionsError.sessionUnavailable(.llm) },
            cancelInference: { _ in }
        )

        let runner = InferenceRunner(
            conversationRepo: makeConversationRepo(),
            messageRepo: makeMessageRepo(),
            runtimeStore: runtimeStore,
            eventEmitter: NoopEventEmitter(),
            idGenerator: .deterministic,
            inferenceSessions: inferenceSessions,
            promptOrchestrator: promptOrchestrator,
            promptConfigResolver: promptConfigResolver,
            languageResolver: { "en" },
            statefulPromptAssembler: StatefulPromptAssemblerPassthrough()
        )

        let now = Date(timeIntervalSince1970: 0)
        let history: [MessageSnapshot] = [
            MessageSnapshot(
                id: UUID(),
                conversationId: conversationId,
                seq: 0,
                isDeleted: false,
                role: .user,
                text: "u1",
                createdAt: now,
                updatedAt: now
            ),
            MessageSnapshot(
                id: UUID(),
                conversationId: conversationId,
                seq: 1,
                isDeleted: false,
                role: .assistant,
                text: "a1",
                createdAt: now.addingTimeInterval(1),
                updatedAt: now.addingTimeInterval(1)
            ),
            MessageSnapshot(
                id: UUID(),
                conversationId: conversationId,
                seq: 2,
                isDeleted: false,
                role: .user,
                text: "u2",
                createdAt: now.addingTimeInterval(2),
                updatedAt: now.addingTimeInterval(2)
            )
        ]

        let request = InferenceRequest(
            session: SessionState(
                capability: .llm,
                provider: makeAppleProvider(),
                phase: .connected
            ),
            conversationId: conversationId,
            model: "test",
            params: nil,
            responseID: responseId,
            history: history,
            promptMode: .text
        )

        let result = await runner.handleAppleOverflow(
            request: request,
            responseId: responseId,
            inferenceId: inferenceId
        )

        XCTAssertNotNil(result)
        XCTAssertEqual(
            capability.ensureHistory(),
            [
                PromptChunk(role: .user, content: "u1"),
                PromptChunk(role: .assistant, content: "a1")
            ]
        )
    }
}

@available(iOS 26, macOS 26, *)
private func makeTranscript(system: [String], history: [PromptChunk]) throws -> Transcript {
    let utils = AppleTranscriptUtils()
    return try XCTUnwrap(
        utils.transcript(
            systemPrompts: system.map { PromptChunk(role: .system, content: $0) },
            history: history,
            dropLastHistoryEntry: false
        )
    )
}

private func makeConversationRepo() -> ConversationRepo {
    let storage = try! Storage.makeInMemoryTestStorage()
    return storage.conversations
}

private func makeMessageRepo() -> MessageRepo {
    let storage = try! Storage.makeInMemoryTestStorage()
    return storage.messages
}

private actor CapturingEventEmitter: RealtimeEventEmitting {
    private var created: [MessageDTO] = []

    func sendMessageIgnored(id: UUID) async {}
    func sendMessageCreated(_ dto: MessageDTO, conversationId: UUID) async throws {
        created.append(dto)
    }
    func sendMessageUpdated(_ dto: MessageDTO, conversationId: UUID) async throws {}
    func sendConversationStateChanged(_ dto: ConversationDTO) async {}
    func sendConversationDeleted(conversationId: UUID) async {}
    func broadcastToAllConnections(_ event: any RealtimeEvent) async {}
    func sendError(msg: String, ws: WebSocket?, conversationId: UUID?, details: [String: String]) async {}

    func createdMessages() -> [MessageDTO] {
        created
    }
}

private struct NoopEventEmitter: RealtimeEventEmitting {
    func sendMessageIgnored(id: UUID) async {}
    func sendMessageCreated(_ dto: MessageDTO, conversationId: UUID) async throws {}
    func sendMessageUpdated(_ dto: MessageDTO, conversationId: UUID) async throws {}
    func sendConversationStateChanged(_ dto: ConversationDTO) async {}
    func sendConversationDeleted(conversationId: UUID) async {}
    func broadcastToAllConnections(_ event: any RealtimeEvent) async {}
    func sendError(msg: String, ws: WebSocket?, conversationId: UUID?, details: [String: String]) async {}
}

private struct TestLlmSummarizer: LlmSummarizer {
    let handler: @Sendable (LlmInferenceRequest, PromptEnvelope) async throws -> String

    func summarize(
        request: LlmInferenceRequest,
        promptEnvelope: PromptEnvelope
    ) async throws -> String {
        try await handler(request, promptEnvelope)
    }
}

@available(iOS 26, macOS 26, *)
private actor TranscriptCapture {
    private var items: [Transcript] = []

    func record(_ transcript: Transcript) {
        items.append(transcript)
    }

    func values() -> [Transcript] {
        items
    }
}

@available(iOS 26, macOS 26, *)
private final class FakeOverflowCapability: StatefulLlmCapability, SummarizingLlmCapability, @unchecked Sendable {
    var modelProvisioning: ModelProvisioning? { nil }
    var conversationsFacet: LlmConversationsFacet? { nil }
    var transportConnection: (any TransportConnection)? { nil }

    private var context: StatefulTranscriptContext?
    private var failContext: Bool
    private var ensuredInstructions: [String]?
    private var ensuredHistory: [PromptChunk]?
    private let transcriptCapture: TranscriptCapture?

    init(
        context: StatefulTranscriptContext?,
        failContext: Bool,
        transcriptCapture: TranscriptCapture? = nil
    ) {
        self.context = context
        self.failContext = failContext
        self.transcriptCapture = transcriptCapture
    }

    func listModels(_ request: LlmModelListRequest) async throws -> [LlmModel] {
        _ = request
        return []
    }

    func createResponse(_ request: LlmInferenceRequest) async throws -> LlmResponseResult {
        _ = request
        throw ProviderError.operationFailed("unimplemented")
    }

    func resumeResponse(_ request: LlmResponseResumeRequest) async throws -> LlmResponseResult {
        _ = request
        throw ProviderError.operationFailed("unimplemented")
    }

    func cancelResponse(_ cancellation: LlmResponseCancellation) async throws {
        _ = cancellation
    }

    func modelListError(for requestID: UUID) async -> String? {
        _ = requestID
        return nil
    }

    func unloadModel(_ modelID: String) async throws {
        _ = modelID
    }

    func ensureSession(
        conversationID: UUID,
        instructions: [String],
        history: [PromptChunk],
        tools: [ToolDefinitionDTO]
    ) async throws {
        _ = conversationID
        _ = tools
        ensuredInstructions = instructions
        ensuredHistory = history
    }

    func sendTurn(
        conversationID: UUID,
        responseID: UUID,
        userText: String,
        params: LLMParams?
    ) async throws -> LlmResponseResult {
        _ = userText
        _ = params
        let message = ConversationItemAddedEvent(
            conversation_id: conversationID,
            message: MessageDTO(
                id: UUID(),
                conversation_id: conversationID,
                seq: 0,
                role: .assistant,
                text: "ok",
                created_at: Date(),
                updated_at: Date()
            )
        )
        let completion = ConversationResponseCompletedEvent(
            conversation_id: conversationID,
            response_id: responseID,
            updated_at: Date()
        )
        return .completed(
            message: message,
            completion: completion
        )
    }

    func statefulContext(
        conversationID: UUID,
        dropLastUser: Bool
    ) async throws -> StatefulTranscriptContext {
        _ = conversationID
        _ = dropLastUser
        if failContext {
            throw ProviderError.operationFailed("context unavailable")
        }
        var effective = context ?? StatefulTranscriptContext(instructions: nil, history: [])
        if dropLastUser,
           let last = effective.history.last,
           last.role == .user {
            effective.history = Array(effective.history.dropLast())
        }
        return effective
    }

    func summarize(
        request: LlmInferenceRequest,
        promptEnvelope: PromptEnvelope
    ) async throws -> String {
        _ = request
        let utils = AppleTranscriptUtils()
        var history = promptEnvelope.history
        history.removeAll {
            $0.role == .user
                && $0.content == SummarizerPrompt.text
        }
        if let transcript = utils.transcript(
            systemPrompts: promptEnvelope.systemPrompts,
            history: history,
            dropLastHistoryEntry: false
        ) {
            await transcriptCapture?.record(transcript)
        }
        return "SUMMARY_LIVE"
    }

    func ensureInstructions() -> [String]? {
        ensuredInstructions
    }

    func ensureHistory() -> [PromptChunk]? {
        ensuredHistory
    }

    func setFailContext(_ value: Bool) {
        failContext = value
    }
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

@available(iOS 26, macOS 26, *)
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
