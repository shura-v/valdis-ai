import XCTest
@testable import Valdis
import FoundationModels
import Vapor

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
                contextWindowTokens: 8,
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

        let systemPrompts = await runner.makeSystemPrompts(
            provider: provider,
            mode: .text,
            params: nil
        )
        XCTAssertEqual(systemPrompts, [
            PromptChunk(role: .system, content: "GLOBAL_PROMPT"),
            PromptChunk(role: .system, content: "TEXT_PROMPT")
        ])

        let instructions = await runner.makeInstructions(
            systemPrompts: systemPrompts ?? [],
            summaryText: "SUMMARY_NEW"
        )
        XCTAssertEqual(
            instructions,
            [
                "GLOBAL_PROMPT",
                "TEXT_PROMPT",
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

        let systemPrompts = await runner.makeSystemPrompts(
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
                    contextWindowTokens: 8,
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
}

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
    func broadcastToAllConnections(_ event: any RealtimeEvent) async {}
    func sendError(msg: String, ws: WebSocket?, conversationId: UUID?, details: [String: String]) async {}
}
