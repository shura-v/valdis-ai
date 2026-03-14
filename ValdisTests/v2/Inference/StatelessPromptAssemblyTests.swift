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

        _ = try await runner.runStateless(
            request: request,
            requestId: responseId,
            replyToMessageID: responseId,
            responseId: responseId,
            inferenceId: inferenceId,
            currentState: sessionState
        )

        let promptEnvelope = await capture.lastRequest?.promptEnvelope
        let historyChunks = promptEnvelope?.history ?? []
        let systemPrompts = promptEnvelope?.systemPrompts ?? []

        XCTAssertEqual(
            systemPrompts.map(\.content),
            [
                "GLOBAL_PROMPT",
                "TEXT_PROMPT",
                "SUMMARY",
                "If the conversation transcript contradicts the summary, trust the transcript; the summary may be incomplete."
            ]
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

        _ = try await runner.runStateless(
            request: request,
            requestId: responseId,
            replyToMessageID: responseId,
            responseId: responseId,
            inferenceId: inferenceId,
            currentState: sessionState
        )

        let systemPrompts = await capture.lastRequest?.promptEnvelope?.systemPrompts.map(\.content) ?? []
        let joinedPrompts = systemPrompts.joined(separator: "\n")
        XCTAssertTrue(joinedPrompts.localizedCaseInsensitiveContains("masculine"))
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

        _ = try await runner.runStateless(
            request: request,
            requestId: responseId,
            replyToMessageID: responseId,
            responseId: responseId,
            inferenceId: inferenceId,
            currentState: sessionState
        )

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
            tools: [ToolDefinitionCatalog.nearbyPlaces.definition(enabled: true)]
        )

        _ = try await runner.runStateless(
            request: request,
            requestId: responseId,
            replyToMessageID: responseId,
            responseId: responseId,
            inferenceId: inferenceId,
            currentState: sessionState
        )

        let systemPrompts = await capture.lastRequest?.promptEnvelope?.systemPrompts.map(\.content) ?? []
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

        _ = try await runner.runStateless(
            request: request,
            requestId: responseId,
            replyToMessageID: responseId,
            responseId: responseId,
            inferenceId: inferenceId,
            currentState: sessionState
        )

        let systemPrompts = await capture.lastRequest?.promptEnvelope?.systemPrompts.map(\.content) ?? []
        XCTAssertFalse(systemPrompts.contains {
            $0.contains("For nearby place results")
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

        _ = try await runner.runStateless(
            request: request,
            requestId: responseId,
            replyToMessageID: responseId,
            responseId: responseId,
            inferenceId: inferenceId,
            currentState: sessionState
        )

        let promptHistory = await capture.lastRequest?.promptEnvelope?.history ?? []
        XCTAssertTrue(promptHistory.contains { chunk in
            chunk.role == .user && chunk.content.isEmpty && chunk.attachmentIDs == [attachmentID]
        })
    }
}

private actor CapturingInferenceSessions {
    private(set) var lastRequest: LlmInferenceRequest?

    nonisolated func client() -> InferenceSessionsClient {
        let actor = self
        return InferenceSessionsClient(
            current: { _ in nil },
            observeStream: { _, _ in AsyncStream { $0.finish() } },
            withSession: { _, _ in },
            runInferenceEvents: { command in
                await actor.record(command.request)
                return AsyncStream { continuation in
                    continuation.yield(
                        .completed(
                            message: ConversationItemAddedEvent(
                                conversation_id: command.request.conversationID,
                                message: MessageDTO(
                                    id: UUID(),
                                    conversation_id: command.request.conversationID,
                                    seq: 0,
                                    role: .assistant,
                                    text: "ok",
                                    created_at: Date(),
                                    updated_at: Date()
                                )
                            ),
                            completion: ConversationResponseCompletedEvent(
                                conversation_id: command.request.conversationID,
                                response_id: command.request.responseID,
                                updated_at: Date()
                            )
                        )
                    )
                    continuation.finish()
                }
            },
            resumeInferenceEvents: { _ in throw InferenceSessionsError.sessionUnavailable(.llm) },
            cancelInference: { _ in }
        )
    }

    private func record(_ request: LlmInferenceRequest) {
        lastRequest = request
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
    func sendError(msg: String, ws: WebSocket?, conversationId: UUID?, details: [String: String]) async {}
}
