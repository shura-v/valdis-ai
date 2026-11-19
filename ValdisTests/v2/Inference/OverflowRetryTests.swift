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

        let systemPrompts = await runner.promptContext.makeSystemPrompts(
            request: request,
            provider: provider,
            mode: .text,
            params: nil
        )
        XCTAssertEqual(systemPrompts, [
            PromptChunk(role: .system, content: "GLOBAL_PROMPT"),
            PromptChunk(role: .system, content: "APPLE_TEXT_PROMPT")
        ])

        let instructions = runner.promptContext.makeInstructions(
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

        let systemPrompts = await runner.promptContext.makeSystemPrompts(
            request: request,
            provider: provider,
            mode: .text,
            params: nil
        )
        XCTAssertNil(systemPrompts)
    }

    func testMakeSystemPromptsAddsGeneralToolPolicyWhenToolsEnabled() async {
        let runner = InferenceRunner(
            conversationRepo: makeConversationRepo(),
            messageRepo: makeMessageRepo(),
            runtimeStore: ConversationRuntimeStore(),
            eventEmitter: NoopEventEmitter(),
            idGenerator: .deterministic,
            inferenceSessions: .noop,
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

        let provider = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .ollama,
            label: "Ollama",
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
            params: nil,
            tools: [ClientToolRegistry.nearbyPlaces.definition(enabled: true)]
        )

        let systemPrompts = await runner.promptContext.makeSystemPrompts(
            request: request,
            provider: provider,
            mode: .text,
            params: nil
        )

        XCTAssertTrue(systemPrompts?.contains(where: {
            $0.content.contains("Tools are optional.")
        }) == true)
        XCTAssertTrue(systemPrompts?.contains(where: {
            $0.content.contains("For nearby place results")
        }) == true)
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

        await runner.promptContext.persistSummaryCheckpoint(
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
                    throw AppError.inferenceUnsupportedCapability(capabilityValue)
                }
                try await body(llmSession, sessionState)
            },
            runInferenceEvents: { _ in throw AppError.inferenceSessionUnavailable(sessionState, capability: .llm) },
            resumeInferenceEvents: { _ in throw AppError.inferenceSessionUnavailable(sessionState, capability: .llm) },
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
                    id: "nearby_places",
                    name: NearbyPlacesTool.name,
                    display_name: "Nearby Places",
                    description: "Finds nearby places using the user's current location.",
                    input_schema: .object([
                        "type": .string("object"),
                        "properties": .object([:]),
                        "additionalProperties": .bool(false)
                    ]),
                    enabled: true
                )
            ]
        )

        let result = await collectEvents(
            runner.handleAppleOverflowEvents(
                request: request,
                responseId: responseId,
                inferenceId: inferenceId
            )
        ).last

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
                enabledToolPromptInstructions(for: request.tools).first!,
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
            runInferenceEvents: { _ in throw AppError.inferenceSessionUnavailable(nil, capability: .llm) },
            resumeInferenceEvents: { _ in throw AppError.inferenceSessionUnavailable(nil, capability: .llm) },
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

        let result = await collectEvents(
            runner.handleAppleOverflowEvents(
                request: request,
                responseId: responseId,
                inferenceId: inferenceId
            )
        ).last

        XCTAssertNotNil(result)
        XCTAssertEqual(
            capability.ensureHistory(),
            [
                PromptChunk(role: .user, content: "u1"),
                PromptChunk(role: .assistant, content: "a1")
            ]
        )
    }

    func testOverflowRetryEventsContinueToolLoop() async throws {
        let conversationId = UUID()
        let inferenceId = UUID()
        let responseId = UUID()
        let runtimeStore = ConversationRuntimeStore()
        await runtimeStore.setActive(conversationId: conversationId, inferenceId: inferenceId)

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
        capability.initialEvents = { conversationID, responseID in
            AsyncStream { continuation in
                let now = Date(timeIntervalSince1970: 0)
                let toolCallID = UUID(uuidString: "00000000-0000-0000-0000-000000000123")!
                continuation.yield(
                    .toolCall(
                        InferenceToolCallEvent(
                            conversationID: conversationID,
                            responseID: responseID,
                            toolCallID: toolCallID,
                            providerToolCallID: "apple-tool-1",
                            toolName: NearbyPlacesTool.name,
                            arguments: .object(["city": .string("Moscow")]),
                            phase: .started,
                            updatedAt: now
                        )
                    )
                )
                continuation.yield(
                    .failed(
                        ConversationResponseFailedEvent(
                            conversationID: conversationID,
                            responseID: responseID,
                            error: RealtimeErrorPayload(
                                message: AppError(code: .inference(.toolLoopRequired)).userFacingMessage,
                                details: [
                                    "app_error_code": AppErrorCode.inference(.toolLoopRequired).stableCode
                                ]
                            ),
                            updatedAt: now
                        )
                    )
                )
                continuation.finish()
            }
        }
        capability.continuationEvents = { conversationID, responseID in
            AsyncStream { continuation in
                let now = Date(timeIntervalSince1970: 1)
                continuation.yield(
                    .completed(
                        message: ConversationItemAddedEvent(
                            conversation_id: conversationID,
                            message: MessageDTO(
                                id: UUID(),
                                conversation_id: conversationID,
                                seq: 0,
                                role: .assistant,
                                text: "tool answer",
                                created_at: now,
                                updated_at: now
                            )
                        ),
                        completion: ConversationResponseCompletedEvent(
                            conversation_id: conversationID,
                            response_id: responseID,
                            updated_at: now
                        )
                    )
                )
                continuation.finish()
            }
        }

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
                return try await body(session, state)
            },
            runInferenceEvents: { _ in throw AppError.inferenceSessionUnavailable(nil, capability: .llm) },
            resumeInferenceEvents: { _ in throw AppError.inferenceSessionUnavailable(nil, capability: .llm) },
            cancelInference: { _ in }
        )

        let runner = InferenceRunner(
            conversationRepo: makeConversationRepo(),
            messageRepo: makeMessageRepo(),
            runtimeStore: runtimeStore,
            eventEmitter: NoopEventEmitter(),
            idGenerator: .deterministic,
            inferenceSessions: inferenceSessions,
            promptOrchestrator: PromptOrchestrator(promptTemplates: .testValue),
            promptConfigResolver: { provider, _ in
                guard provider != nil else { return nil }
                return PromptOrchestratorConfig(maxPromptTokens: 1024)
            },
            languageResolver: { "en" },
            statefulPromptAssembler: StatefulPromptAssemblerPassthrough(),
            toolExecutor: ToolExecutorClient(
                execute: { request in
                    .success(
                        ToolExecutionResult(
                            toolCallID: request.toolCallID,
                            toolName: request.toolName,
                            output: .object(["city": .string("Moscow")])
                        )
                    )
                }
            )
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
                createdAt: now,
                updatedAt: now
            ),
            MessageSnapshot(
                id: UUID(),
                conversationId: conversationId,
                seq: 2,
                isDeleted: false,
                role: .user,
                text: "u2",
                createdAt: now,
                updatedAt: now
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
            promptMode: .text,
            tools: [
                ToolDefinitionDTO(
                    id: "nearby_places",
                    name: NearbyPlacesTool.name,
                    display_name: "Nearby Places",
                    description: "Finds nearby places using the user's current location.",
                    input_schema: .object([:]),
                    enabled: true
                )
            ]
        )

        let events = await runner.handleAppleOverflowEvents(
            request: request,
            responseId: responseId,
            inferenceId: inferenceId
        )

        let collected = await collectEvents(events)
        XCTAssertEqual(
            collected.compactMap { event -> InferenceToolCallPhase? in
                guard case let .toolCall(payload) = event else { return nil }
                return payload.phase
            },
            [.started, .completed]
        )
        XCTAssertTrue(collected.contains { event in
            if case .completed = event { return true }
            return false
        })
    }

    func testOverflowRetryCollectsCompletedResultAfterToolLoop() async throws {
        let conversationId = UUID()
        let inferenceId = UUID()
        let responseId = UUID()
        let runtimeStore = ConversationRuntimeStore()
        await runtimeStore.setActive(conversationId: conversationId, inferenceId: inferenceId)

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
        capability.initialEvents = { conversationID, responseID in
            AsyncStream { continuation in
                let now = Date(timeIntervalSince1970: 0)
                let toolCallID = UUID(uuidString: "00000000-0000-0000-0000-000000000124")!
                continuation.yield(
                    .toolCall(
                        InferenceToolCallEvent(
                            conversationID: conversationID,
                            responseID: responseID,
                            toolCallID: toolCallID,
                            providerToolCallID: "apple-tool-2",
                            toolName: NearbyPlacesTool.name,
                            arguments: .object(["city": .string("Moscow")]),
                            phase: .started,
                            updatedAt: now
                        )
                    )
                )
                continuation.yield(
                    .failed(
                        ConversationResponseFailedEvent(
                            conversationID: conversationID,
                            responseID: responseID,
                            error: RealtimeErrorPayload(
                                message: AppError(code: .inference(.toolLoopRequired)).userFacingMessage,
                                details: [
                                    "app_error_code": AppErrorCode.inference(.toolLoopRequired).stableCode
                                ]
                            ),
                            updatedAt: now
                        )
                    )
                )
                continuation.finish()
            }
        }
        capability.continuationEvents = { conversationID, responseID in
            AsyncStream { continuation in
                let now = Date(timeIntervalSince1970: 1)
                continuation.yield(
                    .completed(
                        message: ConversationItemAddedEvent(
                            conversation_id: conversationID,
                            message: MessageDTO(
                                id: UUID(),
                                conversation_id: conversationID,
                                seq: 0,
                                role: .assistant,
                                text: "tool answer",
                                created_at: now,
                                updated_at: now
                            )
                        ),
                        completion: ConversationResponseCompletedEvent(
                            conversation_id: conversationID,
                            response_id: responseID,
                            updated_at: now
                        )
                    )
                )
                continuation.finish()
            }
        }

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
                return try await body(session, state)
            },
            runInferenceEvents: { _ in throw AppError.inferenceSessionUnavailable(nil, capability: .llm) },
            resumeInferenceEvents: { _ in throw AppError.inferenceSessionUnavailable(nil, capability: .llm) },
            cancelInference: { _ in }
        )

        let runner = InferenceRunner(
            conversationRepo: makeConversationRepo(),
            messageRepo: makeMessageRepo(),
            runtimeStore: runtimeStore,
            eventEmitter: NoopEventEmitter(),
            idGenerator: .deterministic,
            inferenceSessions: inferenceSessions,
            promptOrchestrator: PromptOrchestrator(promptTemplates: .testValue),
            promptConfigResolver: { provider, _ in
                guard provider != nil else { return nil }
                return PromptOrchestratorConfig(maxPromptTokens: 1024)
            },
            languageResolver: { "en" },
            statefulPromptAssembler: StatefulPromptAssemblerPassthrough(),
            toolExecutor: ToolExecutorClient(
                execute: { request in
                    .success(
                        ToolExecutionResult(
                            toolCallID: request.toolCallID,
                            toolName: request.toolName,
                            output: .object(["city": .string("Moscow")])
                        )
                    )
                }
            )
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
                createdAt: now,
                updatedAt: now
            ),
            MessageSnapshot(
                id: UUID(),
                conversationId: conversationId,
                seq: 2,
                isDeleted: false,
                role: .user,
                text: "u2",
                createdAt: now,
                updatedAt: now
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
            promptMode: .text,
            tools: [
                ToolDefinitionDTO(
                    id: "nearby_places",
                    name: NearbyPlacesTool.name,
                    display_name: "Nearby Places",
                    description: "Finds nearby places using the user's current location.",
                    input_schema: .object([:]),
                    enabled: true
                )
            ]
        )

        let result = await collectEvents(
            runner.handleAppleOverflowEvents(
                request: request,
                responseId: responseId,
                inferenceId: inferenceId
            )
        ).last

        guard let result, case let .completed(message, _) = result else {
            return XCTFail("Expected completed overflow retry result")
        }
        XCTAssertEqual(message.message.text, "tool answer")
    }

    func testRunEventsFallsBackToOverflowFailureWhenRetryStreamFinishesEarly() async throws {
        let conversationId = UUID()
        let responseId = UUID()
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
        capability.throwOverflowOnFirstTurnEvents = true
        capability.initialEvents = { _, _ in
            AsyncStream { continuation in
                continuation.finish()
            }
        }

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
                return try await body(session, state)
            },
            runInferenceEvents: { _ in throw AppError.inferenceSessionUnavailable(nil, capability: .llm) },
            resumeInferenceEvents: { _ in throw AppError.inferenceSessionUnavailable(nil, capability: .llm) },
            cancelInference: { _ in }
        )

        let runner = InferenceRunner(
            conversationRepo: makeConversationRepo(),
            messageRepo: makeMessageRepo(),
            runtimeStore: ConversationRuntimeStore(),
            eventEmitter: NoopEventEmitter(),
            idGenerator: .deterministic,
            inferenceSessions: inferenceSessions,
            promptOrchestrator: PromptOrchestrator(promptTemplates: .testValue),
            promptConfigResolver: { provider, _ in
                guard provider != nil else { return nil }
                return PromptOrchestratorConfig(maxPromptTokens: 1024)
            },
            languageResolver: { "en" },
            statefulPromptAssembler: StaticStatefulPromptAssembler(
                prompt: StatefulPrompt(
                    instructions: ["CTX_SYS"],
                    userText: "u2",
                    summary: nil,
                    transcriptHistory: [
                        PromptChunk(role: .user, content: "u1"),
                        PromptChunk(role: .assistant, content: "a1")
                    ]
                )
            )
        )

        let now = Date(timeIntervalSince1970: 0)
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
            history: [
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
                    createdAt: now,
                    updatedAt: now
                ),
                MessageSnapshot(
                    id: UUID(),
                    conversationId: conversationId,
                    seq: 2,
                    isDeleted: false,
                    role: .user,
                    text: "u2",
                    createdAt: now,
                    updatedAt: now
                )
            ],
            promptMode: .text
        )

        let events = try await runner.runEvents(request)
        let collected = await collectEvents(events)
        guard let last = collected.last, case let .failed(failed) = last else {
            return XCTFail("Expected terminal failed event, got \(collected)")
        }
        XCTAssertEqual(
            failed.error.details["app_error_code"],
            AppError.from(LlmOverflowError.contextWindowExceeded).code.stableCode
        )
    }

    func testRunEventsFallsBackToOriginalOverflowFailureWhenRetryAfterFailedEventFinishesEarly() async throws {
        let conversationId = UUID()
        let responseId = UUID()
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
        capability.initialEvents = { currentConversationId, currentResponseId in
            AsyncStream { continuation in
                continuation.yield(
                    .failed(
                        ConversationResponseFailedEvent(
                            conversation_id: currentConversationId,
                            response_id: currentResponseId,
                            error: RealtimeErrorPayload(
                                message: AppError.from(LlmOverflowError.contextWindowExceeded).userFacingMessage,
                                details: [
                                    "app_error_code": AppError.from(LlmOverflowError.contextWindowExceeded).code.stableCode
                                ]
                            ),
                            updated_at: Date(timeIntervalSince1970: 0)
                        )
                    )
                )
                continuation.finish()
            }
        }
        capability.continuationEvents = { _, _ in
            AsyncStream { continuation in
                continuation.finish()
            }
        }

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
                return try await body(session, state)
            },
            runInferenceEvents: { _ in throw AppError.inferenceSessionUnavailable(nil, capability: .llm) },
            resumeInferenceEvents: { _ in throw AppError.inferenceSessionUnavailable(nil, capability: .llm) },
            cancelInference: { _ in }
        )

        let runner = InferenceRunner(
            conversationRepo: makeConversationRepo(),
            messageRepo: makeMessageRepo(),
            runtimeStore: ConversationRuntimeStore(),
            eventEmitter: NoopEventEmitter(),
            idGenerator: .deterministic,
            inferenceSessions: inferenceSessions,
            promptOrchestrator: PromptOrchestrator(promptTemplates: .testValue),
            promptConfigResolver: { provider, _ in
                guard provider != nil else { return nil }
                return PromptOrchestratorConfig(maxPromptTokens: 1024)
            },
            languageResolver: { "en" },
            statefulPromptAssembler: StaticStatefulPromptAssembler(
                prompt: StatefulPrompt(
                    instructions: ["CTX_SYS"],
                    userText: "u2",
                    summary: nil,
                    transcriptHistory: [
                        PromptChunk(role: .user, content: "u1"),
                        PromptChunk(role: .assistant, content: "a1")
                    ]
                )
            )
        )

        let now = Date(timeIntervalSince1970: 0)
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
            history: [
                MessageSnapshot(
                    id: UUID(),
                    conversationId: conversationId,
                    seq: 0,
                    isDeleted: false,
                    role: .user,
                    text: "u1",
                    createdAt: now,
                    updatedAt: now
                )
            ],
            promptMode: .text
        )

        let events = try await runner.runEvents(request)
        let collected = await collectEvents(events)
        guard let last = collected.last, case let .failed(failed) = last else {
            return XCTFail("Expected terminal failed event, got \(collected)")
        }
        XCTAssertEqual(
            failed.error.details["app_error_code"],
            AppError.from(LlmOverflowError.contextWindowExceeded).code.stableCode
        )
    }

    func testRunEventsStreamsPartialRetryEventsAndFailsControlledWhenRetryEndsEarly() async throws {
        let conversationId = UUID()
        let responseId = UUID()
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
        capability.initialEvents = { currentConversationId, currentResponseId in
            AsyncStream { continuation in
                continuation.yield(
                    .textDelta(
                        InferenceTextDeltaEvent(
                            conversationID: currentConversationId,
                            responseID: currentResponseId,
                            text: "partial retry",
                            updatedAt: Date(timeIntervalSince1970: 1)
                        )
                    )
                )
                continuation.finish()
            }
        }
        capability.continuationEvents = { _, _ in
            AsyncStream { continuation in
                continuation.finish()
            }
        }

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
                return try await body(session, state)
            },
            runInferenceEvents: { _ in throw AppError.inferenceSessionUnavailable(nil, capability: .llm) },
            resumeInferenceEvents: { _ in throw AppError.inferenceSessionUnavailable(nil, capability: .llm) },
            cancelInference: { _ in }
        )

        let runtimeStore = ConversationRuntimeStore()
        let runner = InferenceRunner(
            conversationRepo: makeConversationRepo(),
            messageRepo: makeMessageRepo(),
            runtimeStore: runtimeStore,
            eventEmitter: NoopEventEmitter(),
            idGenerator: .deterministic,
            inferenceSessions: inferenceSessions,
            promptOrchestrator: PromptOrchestrator(promptTemplates: .testValue),
            promptConfigResolver: { provider, _ in
                guard provider != nil else { return nil }
                return PromptOrchestratorConfig(maxPromptTokens: 1024)
            },
            languageResolver: { "en" },
            statefulPromptAssembler: StaticStatefulPromptAssembler(
                prompt: StatefulPrompt(
                    instructions: ["CTX_SYS"],
                    userText: "u2",
                    summary: nil,
                    transcriptHistory: [
                        PromptChunk(role: .user, content: "u1"),
                        PromptChunk(role: .assistant, content: "a1")
                    ]
                )
            )
        )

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
            history: [
                MessageSnapshot(
                    id: UUID(),
                    conversationId: conversationId,
                    seq: 0,
                    isDeleted: false,
                    role: .user,
                    text: "u1",
                    createdAt: Date(timeIntervalSince1970: 0),
                    updatedAt: Date(timeIntervalSince1970: 0)
                ),
                MessageSnapshot(
                    id: UUID(),
                    conversationId: conversationId,
                    seq: 1,
                    isDeleted: false,
                    role: .assistant,
                    text: "a1",
                    createdAt: Date(timeIntervalSince1970: 1),
                    updatedAt: Date(timeIntervalSince1970: 1)
                ),
                MessageSnapshot(
                    id: UUID(),
                    conversationId: conversationId,
                    seq: 2,
                    isDeleted: false,
                    role: .user,
                    text: "u2",
                    createdAt: Date(timeIntervalSince1970: 2),
                    updatedAt: Date(timeIntervalSince1970: 2)
                )
            ],
            promptMode: .text
        )

        let inferenceId = UUID()
        await runtimeStore.setActive(
            conversationId: conversationId,
            inferenceId: inferenceId
        )

        guard let retryEvents = await runner.handleAppleOverflowEvents(
            request: request,
            responseId: responseId,
            inferenceId: inferenceId
        ) else {
            return XCTFail("Expected overflow retry stream")
        }

        let replayPair = AsyncStream<InferenceEvent>.makeStream(bufferingPolicy: .unbounded)
        let replayContext = InferenceRunner.ExecutionContext(
            currentState: request.session,
            inferenceId: inferenceId,
            responseId: responseId,
            requestId: UUID(),
            replyToMessageID: UUID(),
            promptAssemblyMode: .stateful
        )

        let replayResult = await runner.replayOverflowRetryEvents(
            retryEvents,
            request: request,
            context: replayContext,
            continuation: replayPair.continuation
        )

        switch replayResult {
        case .endedEarlyAfterOutput:
            let appError = AppError(code: .inference(.streamEndedEarly))
            replayPair.continuation.yield(
                .failed(
                    ConversationResponseFailedEvent(
                        conversationID: conversationId,
                        responseID: responseId,
                        error: RealtimeErrorPayload(
                            message: appError.userFacingMessage,
                            details: [
                                "app_error_code": appError.code.stableCode
                            ]
                        ),
                        updatedAt: Date(timeIntervalSince1970: 0)
                    )
                )
            )
        case .deliveredTerminal, .endedEarlyWithoutOutput, .abandoned:
            replayPair.continuation.finish()
            return XCTFail("Expected retry stream to end after emitting partial output")
        }

        replayPair.continuation.finish()

        let collected = await collectEvents(replayPair.stream)
        XCTAssertTrue(
            collected.contains { event in
                if case let .textDelta(delta) = event {
                    return delta.text == "partial retry"
                }
                return false
            },
            "Collected events: \(collected)"
        )
        guard let last = collected.last, case let .failed(failed) = last else {
            return XCTFail("Expected terminal failed event, got \(collected)")
        }
        XCTAssertEqual(
            failed.error.details["app_error_code"],
            AppErrorCode.inference(.streamEndedEarly).stableCode,
            "Collected events: \(collected)"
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
    func sendError(appError: AppError, ws: WebSocket?, conversationId: UUID?, requestId: String?, fallbackDetails: [String: String]) async {}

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
    func sendError(appError: AppError, ws: WebSocket?, conversationId: UUID?, requestId: String?, fallbackDetails: [String: String]) async {}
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
private struct StaticStatefulPromptAssembler: StatefulPromptAssembling {
    let prompt: StatefulPrompt

    func assembleStatefulPrompt(
        for request: InferenceRequest,
        mode: PromptMode,
        inferenceId: UUID
    ) async -> StatefulPrompt? {
        _ = request
        _ = mode
        _ = inferenceId
        return prompt
    }
}

@available(iOS 26, macOS 26, *)
private final class FakeOverflowCapability: StatefulToolLoopContinuingLlmCapability, SummarizingLlmCapability, @unchecked Sendable {
    var modelProvisioning: ModelProvisioning? { nil }
    var conversationsFacet: LlmConversationsFacet? { nil }
    var transportConnection: (any TransportConnection)? { nil }

    private var context: StatefulTranscriptContext?
    private var failContext: Bool
    private var ensuredInstructions: [String]?
    private var ensuredHistory: [PromptChunk]?
    private let transcriptCapture: TranscriptCapture?
    var initialEvents: (@Sendable (_ conversationID: UUID, _ responseID: UUID) -> AsyncStream<InferenceEvent>)?
    var continuationEvents: (@Sendable (_ conversationID: UUID, _ responseID: UUID) -> AsyncStream<InferenceEvent>)?
    var throwOverflowOnFirstTurnEvents = false
    private var sendTurnEventsCallCount = 0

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

    func createResponseEvents(_ request: LlmInferenceRequest) async throws -> AsyncStream<InferenceEvent> {
        _ = request
        throw AppError(code: .provider(.operationFailed))
    }

    func resumeResponseEvents(_ request: LlmResponseResumeRequest) async throws -> AsyncStream<InferenceEvent> {
        _ = request
        throw AppError(code: .provider(.operationFailed))
    }

    func cancelResponse(_ cancellation: LlmResponseCancellation) async throws {
        _ = cancellation
    }

    func unloadModel(_ modelID: String) async throws {
        _ = modelID
    }

    func ensureSession(
        conversationID: UUID,
        instructions: [String],
        history: [PromptChunk],
        tools: [ToolDefinitionDTO],
        clientTools: [ToolDefinitionDTO]
    ) async throws {
        _ = conversationID
        _ = tools
        _ = clientTools
        ensuredInstructions = instructions
        ensuredHistory = history
    }

    func sendTurnEvents(
        conversationID: UUID,
        responseID: UUID,
        userText: String,
        params: LLMParams?
    ) async throws -> AsyncStream<InferenceEvent> {
        _ = userText
        _ = params
        sendTurnEventsCallCount += 1
        if throwOverflowOnFirstTurnEvents, sendTurnEventsCallCount == 1 {
            throw LlmOverflowError.contextWindowExceeded
        }
        if let initialEvents {
            return initialEvents(conversationID, responseID)
        }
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
        return LlmResponseResult.completed(message: message, completion: completion).stream()
    }

    func continueTurnEventsAfterToolResults(
        conversationID: UUID,
        responseID: UUID,
        params: LLMParams?,
        rounds: [ToolExecutionRound]
    ) async throws -> AsyncStream<InferenceEvent> {
        _ = params
        _ = rounds
        if let continuationEvents {
            return continuationEvents(conversationID, responseID)
        }
        return AsyncStream { continuation in
            continuation.finish()
        }
    }

    func statefulContext(
        conversationID: UUID,
        dropLastUser: Bool
    ) async throws -> StatefulTranscriptContext {
        _ = conversationID
        _ = dropLastUser
        if failContext {
            throw AppError(code: .inference(.statefulSessionUnavailable))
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

private func collectEvents(_ stream: AsyncStream<InferenceEvent>?) async -> [InferenceEvent] {
    guard let stream else { return [] }
    var events: [InferenceEvent] = []
    for await event in stream {
        events.append(event)
    }
    return events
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
