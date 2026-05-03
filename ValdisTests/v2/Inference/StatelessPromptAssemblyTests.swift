import XCTest
@testable import Valdis
import FoundationModels
import Vapor

@available(iOS 26, macOS 26, *)
final class StatelessPromptAssemblyTests: XCTestCase {
    func testStatelessPromptIncludesSummaryAndAnchoredTail() async throws {
        let promptOrchestrator = PromptOrchestrator(promptTemplates: .testValue)
        let configResolver: @Sendable (ProviderSnapshot?, LLMParams?) -> PromptOrchestratorConfig? = { provider, _ in
            guard provider != nil else { return nil }
            return PromptOrchestratorConfig(
                maxPromptTokens: 40,
                tokenizer: .init { _ in 1 }
            )
        }

        let capture = CapturingInferenceSessions()
        let runner = InferenceRunner(
            conversationRepo: makeConversationRepo(),
            messageRepo: makeMessageRepo(),
            runtimeStore: ConversationRuntimeStore(),
            eventEmitter: NoopEventEmitter(),
            idGenerator: .deterministic,
            inferenceSessions: capture.client(),
            promptOrchestrator: promptOrchestrator,
            promptConfigResolver: configResolver,
            languageResolver: { "en" },
            statefulPromptAssembler: StatefulPromptAssemblerPassthrough()
        )

        let conversationId = UUID()
        let responseId = UUID()
        let inferenceId = UUID()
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
            phase: .connected
        )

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

        await runner.runtimeStore.setActive(
            conversationId: conversationId,
            inferenceId: inferenceId
        )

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

        let events = try await runner.runStateless(
            request: request,
            requestId: responseId,
            replyToMessageID: responseId,
            responseId: responseId,
            inferenceId: inferenceId,
            currentState: sessionState
        )
        _ = await LlmResponseResult.collect(from: events)

        let promptEnvelope = await capture
            .allRequests()
            .compactMap(\.promptEnvelope)
            .first(where: { envelope in
                envelope.systemPrompts.contains(where: { $0.content == "SUMMARY" })
            })
        let historyChunks = promptEnvelope?.history ?? []
        let systemPrompts = promptEnvelope?.systemPrompts ?? []

        let recordedRequestsCount = await capture.allRequests().count
        XCTAssertEqual(
            systemPrompts.map(\.content),
            [
                "GLOBAL_PROMPT",
                "TEXT_PROMPT",
                "SUMMARY",
                "If the conversation transcript contradicts the summary, trust the transcript; the summary may be incomplete."
            ],
            "Recorded requests: \(recordedRequestsCount), prompt envelope: \(String(describing: promptEnvelope))"
        )

        XCTAssertEqual(historyChunks.last, PromptChunk(role: .user, content: "U2"))
        XCTAssertEqual(
            historyChunks.filter { $0.role == .user && $0.content == "U2" }.count,
            1,
            "Trailing user should appear only once as anchor"
        )
        XCTAssertTrue(historyChunks.contains(PromptChunk(role: .assistant, content: "A2")))
    }

    func testStatelessPromptMapsUnknownVoiceHintToMasculineInstruction() async throws {
        let promptOrchestrator = PromptOrchestrator(promptTemplates: .testValue)
        let configResolver: @Sendable (ProviderSnapshot?, LLMParams?) -> PromptOrchestratorConfig? = { provider, _ in
            guard provider != nil else { return nil }
            return PromptOrchestratorConfig(
                maxPromptTokens: 64,
                tokenizer: .init { _ in 1 }
            )
        }

        let capture = CapturingInferenceSessions()
        let runner = InferenceRunner(
            conversationRepo: makeConversationRepo(),
            messageRepo: makeMessageRepo(),
            runtimeStore: ConversationRuntimeStore(),
            eventEmitter: NoopEventEmitter(),
            idGenerator: .deterministic,
            inferenceSessions: capture.client(),
            promptOrchestrator: promptOrchestrator,
            promptConfigResolver: configResolver,
            languageResolver: { "en" },
            statefulPromptAssembler: StatefulPromptAssemblerPassthrough()
        )

        let conversationId = UUID()
        let responseId = UUID()
        let inferenceId = UUID()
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
            phase: .connected
        )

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

        await runner.runtimeStore.setActive(
            conversationId: conversationId,
            inferenceId: inferenceId
        )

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

        let events = try await runner.runStateless(
            request: request,
            requestId: responseId,
            replyToMessageID: responseId,
            responseId: responseId,
            inferenceId: inferenceId,
            currentState: sessionState
        )
        _ = await LlmResponseResult.collect(from: events)

        let systemPrompts = await capture
            .allRequests()
            .compactMap(\.promptEnvelope)
            .flatMap(\.systemPrompts)
            .map(\.content)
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
        let promptOrchestrator = PromptOrchestrator(promptTemplates: .testValue)
        let configResolver: @Sendable (ProviderSnapshot?, LLMParams?) -> PromptOrchestratorConfig? = { provider, _ in
            guard provider != nil else { return nil }
            return PromptOrchestratorConfig(
                maxPromptTokens: 64,
                tokenizer: .init { _ in 1 }
            )
        }

        let capture = CapturingInferenceSessions()
        let runner = InferenceRunner(
            conversationRepo: makeConversationRepo(),
            messageRepo: makeMessageRepo(),
            runtimeStore: ConversationRuntimeStore(),
            eventEmitter: NoopEventEmitter(),
            idGenerator: .deterministic,
            inferenceSessions: capture.client(),
            promptOrchestrator: promptOrchestrator,
            promptConfigResolver: configResolver,
            languageResolver: { "en" },
            statefulPromptAssembler: StatefulPromptAssemblerPassthrough()
        )

        let conversationId = UUID()
        let responseId = UUID()
        let inferenceId = UUID()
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
            phase: .connected
        )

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

        await runner.runtimeStore.setActive(
            conversationId: conversationId,
            inferenceId: inferenceId
        )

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

        let events = try await runner.runStateless(
            request: request,
            requestId: responseId,
            replyToMessageID: responseId,
            responseId: responseId,
            inferenceId: inferenceId,
            currentState: sessionState
        )
        _ = await LlmResponseResult.collect(from: events)

        let systemPrompts = await capture.lastRequest?.promptEnvelope?.systemPrompts.map(\.content) ?? []
        XCTAssertFalse(systemPrompts.contains {
            $0.contains("voice style")
        })
    }

    func testStatelessPromptAddsNearbyPlacesInstructionWhenToolEnabled() async throws {
        let promptOrchestrator = PromptOrchestrator(promptTemplates: .testValue)
        let configResolver: @Sendable (ProviderSnapshot?, LLMParams?) -> PromptOrchestratorConfig? = { provider, _ in
            guard provider != nil else { return nil }
            return PromptOrchestratorConfig(
                maxPromptTokens: 64,
                tokenizer: .init { _ in 1 }
            )
        }

        let capture = CapturingInferenceSessions()
        let runner = InferenceRunner(
            conversationRepo: makeConversationRepo(),
            messageRepo: makeMessageRepo(),
            runtimeStore: ConversationRuntimeStore(),
            eventEmitter: NoopEventEmitter(),
            idGenerator: .deterministic,
            inferenceSessions: capture.client(),
            promptOrchestrator: promptOrchestrator,
            promptConfigResolver: configResolver,
            languageResolver: { "en" },
            statefulPromptAssembler: StatefulPromptAssemblerPassthrough()
        )

        let conversationId = UUID()
        let responseId = UUID()
        let inferenceId = UUID()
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
            phase: .connected
        )

        await runner.runtimeStore.setActive(
            conversationId: conversationId,
            inferenceId: inferenceId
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
                    text: "Find coffee nearby",
                    createdAt: Date(),
                    updatedAt: Date()
                )
            ],
            tools: [ClientToolRegistry.nearbyPlaces.definition(enabled: true)]
        )

        let events = try await runner.runStateless(
            request: request,
            requestId: responseId,
            replyToMessageID: responseId,
            responseId: responseId,
            inferenceId: inferenceId,
            currentState: sessionState
        )
        _ = await LlmResponseResult.collect(from: events)

        let systemPrompts = await capture.lastRequest?.promptEnvelope?.systemPrompts.map(\.content) ?? []
        XCTAssertTrue(systemPrompts.contains {
            $0.contains("Tools are optional.")
        })
        XCTAssertTrue(systemPrompts.contains {
            $0.contains("For nearby place results")
        })
    }

    func testStatelessPromptOmitsNearbyPlacesInstructionWhenToolUnavailable() async throws {
        let promptOrchestrator = PromptOrchestrator(promptTemplates: .testValue)
        let configResolver: @Sendable (ProviderSnapshot?, LLMParams?) -> PromptOrchestratorConfig? = { provider, _ in
            guard provider != nil else { return nil }
            return PromptOrchestratorConfig(
                maxPromptTokens: 64,
                tokenizer: .init { _ in 1 }
            )
        }

        let capture = CapturingInferenceSessions()
        let runner = InferenceRunner(
            conversationRepo: makeConversationRepo(),
            messageRepo: makeMessageRepo(),
            runtimeStore: ConversationRuntimeStore(),
            eventEmitter: NoopEventEmitter(),
            idGenerator: .deterministic,
            inferenceSessions: capture.client(),
            promptOrchestrator: promptOrchestrator,
            promptConfigResolver: configResolver,
            languageResolver: { "en" },
            statefulPromptAssembler: StatefulPromptAssemblerPassthrough()
        )

        let conversationId = UUID()
        let responseId = UUID()
        let inferenceId = UUID()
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
            phase: .connected
        )

        await runner.runtimeStore.setActive(
            conversationId: conversationId,
            inferenceId: inferenceId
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
                    text: "Find coffee nearby",
                    createdAt: Date(),
                    updatedAt: Date()
                )
            ],
            tools: []
        )

        let events = try await runner.runStateless(
            request: request,
            requestId: responseId,
            replyToMessageID: responseId,
            responseId: responseId,
            inferenceId: inferenceId,
            currentState: sessionState
        )
        _ = await LlmResponseResult.collect(from: events)

        let systemPrompts = await capture.lastRequest?.promptEnvelope?.systemPrompts.map(\.content) ?? []
        XCTAssertFalse(systemPrompts.contains {
            $0.contains("Tools are optional.")
        })
        XCTAssertFalse(systemPrompts.contains {
            $0.contains("For nearby place results")
        })
    }

    func testStatelessPromptIncludesToolPolicyWhenEnabledToolHasNoInstruction() async throws {
        let promptOrchestrator = PromptOrchestrator(promptTemplates: .testValue)
        let configResolver: @Sendable (ProviderSnapshot?, LLMParams?) -> PromptOrchestratorConfig? = { provider, _ in
            guard provider != nil else { return nil }
            return PromptOrchestratorConfig(
                maxPromptTokens: 64,
                tokenizer: .init { _ in 1 }
            )
        }

        let capture = CapturingInferenceSessions()
        let runner = InferenceRunner(
            conversationRepo: makeConversationRepo(),
            messageRepo: makeMessageRepo(),
            runtimeStore: ConversationRuntimeStore(),
            eventEmitter: NoopEventEmitter(),
            idGenerator: .deterministic,
            inferenceSessions: capture.client(),
            promptOrchestrator: promptOrchestrator,
            promptConfigResolver: configResolver,
            languageResolver: { "en" },
            statefulPromptAssembler: StatefulPromptAssemblerPassthrough()
        )

        let conversationId = UUID()
        let responseId = UUID()
        let inferenceId = UUID()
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
            phase: .connected
        )

        await runner.runtimeStore.setActive(
            conversationId: conversationId,
            inferenceId: inferenceId
        )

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

        let events = try await runner.runStateless(
            request: request,
            requestId: responseId,
            replyToMessageID: responseId,
            responseId: responseId,
            inferenceId: inferenceId,
            currentState: sessionState
        )
        _ = await LlmResponseResult.collect(from: events)

        let systemPrompts = await capture.lastRequest?.promptEnvelope?.systemPrompts.map(\.content) ?? []
        XCTAssertTrue(systemPrompts.contains {
            $0.contains("Tools are optional.")
        })
    }

    func testStatelessPromptPreservesAttachmentOnlyLatestUserTurn() async throws {
        let promptOrchestrator = PromptOrchestrator(promptTemplates: .testValue)
        let configResolver: @Sendable (ProviderSnapshot?, LLMParams?) -> PromptOrchestratorConfig? = { provider, _ in
            guard provider != nil else { return nil }
            return PromptOrchestratorConfig(
                maxPromptTokens: 64,
                tokenizer: .init { _ in 1 }
            )
        }

        let capture = CapturingInferenceSessions()
        let runner = InferenceRunner(
            conversationRepo: makeConversationRepo(),
            messageRepo: makeMessageRepo(),
            runtimeStore: ConversationRuntimeStore(),
            eventEmitter: NoopEventEmitter(),
            idGenerator: .deterministic,
            inferenceSessions: capture.client(),
            promptOrchestrator: promptOrchestrator,
            promptConfigResolver: configResolver,
            languageResolver: { "en" },
            statefulPromptAssembler: StatefulPromptAssemblerPassthrough()
        )

        let conversationId = UUID()
        let responseId = UUID()
        let inferenceId = UUID()
        let attachmentID = UUID()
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
            phase: .connected
        )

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

        await runner.runtimeStore.setActive(
            conversationId: conversationId,
            inferenceId: inferenceId
        )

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

        let events = try await runner.runStateless(
            request: request,
            requestId: responseId,
            replyToMessageID: responseId,
            responseId: responseId,
            inferenceId: inferenceId,
            currentState: sessionState
        )
        _ = await LlmResponseResult.collect(from: events)

        let promptHistory = await capture
            .allRequests()
            .compactMap(\.promptEnvelope)
            .flatMap(\.history)
        XCTAssertTrue(promptHistory.contains { chunk in
            chunk.role == .user && chunk.content.isEmpty && chunk.attachmentIDs == [attachmentID]
        }, "Prompt history: \(promptHistory)")
    }
}

private actor CapturingInferenceSessions {
    private var requests: [LlmInferenceRequest] = []
    private let sessionState: SessionState

    init() {
        let provider = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .ollama,
            label: "Ollama",
            baseURL: ""
        )
        self.sessionState = SessionState(
            capability: .llm,
            provider: provider,
            phase: .connected
        )
    }

    nonisolated func client() -> InferenceSessionsClient {
        let actor = self
        return InferenceSessionsClient(
            current: { _ in await actor.sessionStateValue() },
            observeStream: { _, _ in AsyncStream { $0.finish() } },
            withSession: { _, body in
                let state = await actor.sessionStateValue()
                guard let provider = state.provider else {
                    throw AppError.inferenceSessionUnavailable(state, capability: .llm)
                }
                let session = LlmSession(
                    snapshot: provider,
                    capability: CapturingStatelessCapability { request in
                        await actor.record(request)
                    },
                    policy: SessionPolicy()
                )
                try await body(session, state)
            },
            resumeInferenceEvents: { _ in
                let state = await actor.sessionStateValue()
                throw AppError.inferenceSessionUnavailable(state, capability: .llm)
            },
            cancelInference: { _ in }
        )
    }

    private func record(_ request: LlmInferenceRequest) {
        requests.append(request)
    }

    private func sessionStateValue() -> SessionState {
        sessionState
    }

    func allRequests() -> [LlmInferenceRequest] {
        requests
    }

    var lastRequest: LlmInferenceRequest? {
        requests.last
    }
}

private struct CapturingStatelessCapability: LlmCapability {
    let recordRequest: @Sendable (LlmInferenceRequest) async -> Void

    var modelProvisioning: ModelProvisioning? { nil }
    var conversationsFacet: LlmConversationsFacet? { nil }

    func listModels(_ request: LlmModelListRequest) async throws -> [LlmModel] {
        _ = request
        return []
    }

    func createResponseEvents(_ request: LlmInferenceRequest) async throws -> AsyncStream<InferenceEvent> {
        await recordRequest(request)
        return AsyncStream { continuation in
            continuation.yield(
                .completed(
                    message: ConversationItemAddedEvent(
                        conversation_id: request.conversationID,
                        message: MessageDTO(
                            id: UUID(),
                            conversation_id: request.conversationID,
                            seq: 0,
                            role: .assistant,
                            text: "ok",
                            created_at: Date(),
                            updated_at: Date()
                        )
                    ),
                    completion: ConversationResponseCompletedEvent(
                        conversation_id: request.conversationID,
                        response_id: request.responseID,
                        updated_at: Date()
                    )
                )
            )
            continuation.finish()
        }
    }

    func cancelResponse(_ cancellation: LlmResponseCancellation) async throws {
        _ = cancellation
    }
}

private func makeConversationRepo() -> ConversationRepo {
    let storage = try! Storage.makeInMemoryTestStorage()
    return storage.conversations
}

private func makeMessageRepo() -> MessageRepo {
    let storage = try! Storage.makeInMemoryTestStorage()
    return storage.messages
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
