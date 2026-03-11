import XCTest
@testable import Valdis
import Vapor

final class InferenceRunnerEventStreamTests: XCTestCase {
    func testEventResultCollectorBridgesCompletedEventBackToResponseResult() async {
        let now = Date(timeIntervalSince1970: 10)
        let message = ConversationItemAddedEvent(
            conversationID: UUID(),
            messageID: UUID(),
            seq: 1,
            role: .assistant,
            text: "done",
            createdAt: now,
            updatedAt: now
        )
        let completion = ConversationResponseCompletedEvent(
            conversationID: message.conversationID,
            responseID: UUID(),
            updatedAt: now
        )
        let stream = AsyncStream<InferenceEvent> { continuation in
            continuation.yield(.completed(message: message, completion: completion))
            continuation.finish()
        }

        let result = await collectTerminalResult(from: stream)

        XCTAssertEqual(result, .completed(message: message, completion: completion))
    }

    func testEventResultCollectorIgnoresNonTerminalEventsUntilTerminalResultArrives() async {
        let conversationID = UUID()
        let responseID = UUID()
        let now = Date(timeIntervalSince1970: 10)
        let stream = AsyncStream<InferenceEvent> { continuation in
            continuation.yield(
                .textDelta(
                    InferenceTextDeltaEvent(
                        conversationID: conversationID,
                        responseID: responseID,
                        text: "hel",
                        updatedAt: now
                    )
                )
            )
            continuation.yield(
                .toolCall(
                    InferenceToolCallEvent(
                        conversationID: conversationID,
                        responseID: responseID,
                        toolCallID: UUID(),
                        toolName: "location",
                        phase: .started,
                        detail: "Resolving coordinates",
                        updatedAt: now
                    )
                )
            )
            continuation.yield(
                .cancelled(
                    ConversationResponseCancelledEvent(
                        conversationID: conversationID,
                        responseID: responseID,
                        updatedAt: now
                    )
                )
            )
            continuation.finish()
        }

        let result = await collectTerminalResult(from: stream)

        XCTAssertEqual(
            result,
            .cancelled(
                ConversationResponseCancelledEvent(
                    conversationID: conversationID,
                    responseID: responseID,
                    updatedAt: now
                )
            )
        )
    }

    func testRunEventsYieldsCompletedEvent() async throws {
        let conversationID = UUID()
        let responseID = UUID()
        let messageID = UUID()
        let now = Date(timeIntervalSince1970: 10)
        let result = LlmResponseResult.completed(
            message: ConversationItemAddedEvent(
                conversationID: conversationID,
                messageID: messageID,
                seq: 1,
                role: .assistant,
                text: "done",
                createdAt: now,
                updatedAt: now
            ),
            completion: ConversationResponseCompletedEvent(
                conversationID: conversationID,
                responseID: responseID,
                updatedAt: now
            )
        )
        let sessions = EventStreamInferenceSessions(mode: .result(result))
        let runner = makeRunner(inferenceSessions: sessions.client())

        let events = try await runner.runEvents(
            makeRequest(conversationID: conversationID, responseID: responseID)
        )

        let collected = await collect(events)
        XCTAssertEqual(
            collected,
            [
                .completed(
                    message: ConversationItemAddedEvent(
                        conversationID: conversationID,
                        messageID: messageID,
                        seq: 1,
                        role: .assistant,
                        text: "done",
                        createdAt: now,
                        updatedAt: now
                    ),
                    completion: ConversationResponseCompletedEvent(
                        conversationID: conversationID,
                        responseID: responseID,
                        updatedAt: now
                    )
                )
            ]
        )
    }

    func testRunEventsMapsThrownErrorToFailedEventWithTypedDetails() async throws {
        let conversationID = UUID()
        let responseID = UUID()
        let sessions = EventStreamInferenceSessions(
            mode: .error(ProviderError.capabilityUnavailable("provider missing"))
        )
        let runner = makeRunner(inferenceSessions: sessions.client())

        let events = try await runner.runEvents(
            makeRequest(conversationID: conversationID, responseID: responseID)
        )

        let collected = await collect(events)
        XCTAssertEqual(
            collected,
            [
                .failed(
                    ConversationResponseFailedEvent(
                        conversationID: conversationID,
                        responseID: responseID,
                        error: RealtimeErrorPayload(
                            message: "Provider configuration is invalid. Review your provider settings and try again.",
                            details: [
                                "error_type": "capability_unavailable",
                                "app_error_code": "provider.misconfigured",
                                "provider_error": "capability_unavailable",
                                "provider_reason": "provider missing",
                                "underlying_code": "0",
                                "underlying_description": "provider missing",
                                "underlying_domain": "Valdis.ProviderError"
                            ]
                        ),
                        updatedAt: Date(timeIntervalSince1970: 1)
                    )
                )
            ]
        )
    }

    func testRunEventsAttachesTaskBeforeReturningSoImmediateCancelCancelsUnderlyingInference() async throws {
        let conversationID = UUID()
        let responseID = UUID()
        let sessions = CancellableInferenceSessions()
        let runner = makeRunner(inferenceSessions: sessions.client())

        let events = try await runner.runEvents(
            makeRequest(conversationID: conversationID, responseID: responseID)
        )

        await sessions.waitStarted()
        await runner.runtimeStore.cancelInference(conversationId: conversationID)
        await sessions.waitCancelled()

        let collected = await collect(events)
        XCTAssertTrue(collected.isEmpty)
    }

    func testRunBridgesEventStreamBackToCurrentPersistenceLifecycle() async throws {
        let storage = try Storage.makeInMemoryTestStorage()
        let eventEmitter = CapturingEventEmitter()
        let now = Date(timeIntervalSince1970: 5)
        let conversationID = UUID()
        let responseID = UUID()
        let messageID = UUID()
        try await storage.conversations.upsert(
            ConversationSnapshot(
                id: conversationID,
                title: "Test",
                createdAt: now,
                lastActivityAt: now,
                state: .streaming
            )
        )

        let result = LlmResponseResult.completed(
            message: ConversationItemAddedEvent(
                conversationID: conversationID,
                messageID: messageID,
                seq: 1,
                role: .assistant,
                text: "bridge",
                createdAt: now,
                updatedAt: now
            ),
            completion: ConversationResponseCompletedEvent(
                conversationID: conversationID,
                responseID: responseID,
                updatedAt: now
            )
        )
        let runner = InferenceRunner(
            conversationRepo: storage.conversations,
            messageRepo: storage.messages,
            runtimeStore: ConversationRuntimeStore(),
            eventEmitter: eventEmitter,
            idGenerator: .deterministic,
            dateProvider: DateProvider(now: { Date(timeIntervalSince1970: 1) }),
            inferenceSessions: EventStreamInferenceSessions(mode: .result(result)).client(),
            promptOrchestrator: PromptOrchestrator(promptTemplates: .testValue),
            promptConfigResolver: { provider, _ in
                guard provider != nil else { return nil }
                return PromptOrchestratorConfig(
                    maxPromptTokens: 64,
                    tokenizer: .init { _ in 1 }
                )
            },
            languageResolver: { "en" },
            statefulPromptAssembler: StatefulPromptAssemblerPassthrough()
        )

        try await runner.run(
            makeRequest(conversationID: conversationID, responseID: responseID)
        )

        let stored = try await storage.messages.getSnapshot(messageID)
        XCTAssertEqual(stored?.text, "bridge")
        XCTAssertEqual(stored?.attachmentIDs, [])

        let snapshot = try await storage.conversations.snapshot(conversationID)
        XCTAssertEqual(snapshot?.state, .idle)
        let emitted = await eventEmitter.createdMessages()
        XCTAssertEqual(emitted.first?.text, "bridge")
    }

    private func makeRunner(inferenceSessions: InferenceSessionsClient) -> InferenceRunner {
        InferenceRunner(
            conversationRepo: makeConversationRepoForEventStreamTests(),
            messageRepo: makeMessageRepoForEventStreamTests(),
            runtimeStore: ConversationRuntimeStore(),
            eventEmitter: NoopEventEmitterForEventStreamTests(),
            idGenerator: .deterministic,
            dateProvider: DateProvider(now: { Date(timeIntervalSince1970: 1) }),
            inferenceSessions: inferenceSessions,
            promptOrchestrator: PromptOrchestrator(promptTemplates: .testValue),
            promptConfigResolver: { provider, _ in
                guard provider != nil else { return nil }
                return PromptOrchestratorConfig(
                    maxPromptTokens: 64,
                    tokenizer: .init { _ in 1 }
                )
            },
            languageResolver: { "en" },
            statefulPromptAssembler: StatefulPromptAssemblerPassthrough()
        )
    }

    private func collectTerminalResult(
        from events: AsyncStream<InferenceEvent>
    ) async -> LlmResponseResult? {
        for await event in events {
            if let result = event.terminalResult {
                return result
            }
        }
        return nil
    }

    private func makeRequest(conversationID: UUID, responseID: UUID) -> InferenceRequest {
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

        return InferenceRequest(
            session: sessionState,
            conversationId: conversationID,
            model: "test-model",
            params: nil,
            requestID: responseID,
            responseID: responseID,
            replyToMessageID: responseID,
            history: [
                MessageSnapshot(
                    id: UUID(),
                    conversationId: conversationID,
                    seq: 1,
                    isDeleted: false,
                    role: .user,
                    text: "hello",
                    createdAt: Date(timeIntervalSince1970: 0),
                    updatedAt: Date(timeIntervalSince1970: 0)
                )
            ],
            promptMode: .text
        )
    }

    private func collect(_ stream: AsyncStream<InferenceEvent>) async -> [InferenceEvent] {
        var events: [InferenceEvent] = []
        for await event in stream {
            events.append(event)
        }
        return events
    }
}

private func makeConversationRepoForEventStreamTests() -> ConversationRepo {
    let storage = try! Storage.makeInMemoryTestStorage()
    return storage.conversations
}

private func makeMessageRepoForEventStreamTests() -> MessageRepo {
    let storage = try! Storage.makeInMemoryTestStorage()
    return storage.messages
}

private struct NoopEventEmitterForEventStreamTests: RealtimeEventEmitting {
    func sendMessageIgnored(id: UUID) async {}
    func sendMessageCreated(_ dto: MessageDTO, conversationId: UUID) async throws {}
    func sendMessageUpdated(_ dto: MessageDTO, conversationId: UUID) async throws {}
    func sendConversationStateChanged(_ dto: ConversationDTO) async {}
    func sendConversationDeleted(conversationId: UUID) async {}
    func broadcastToAllConnections(_ event: any RealtimeEvent) async {}
    func sendError(msg: String, ws: WebSocket?, conversationId: UUID?, details: [String: String]) async {}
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

private actor EventStreamInferenceSessions {
    enum Mode: Sendable {
        case result(LlmResponseResult)
        case error(any Error & Sendable)
    }

    private let mode: Mode

    init(mode: Mode) {
        self.mode = mode
    }

    nonisolated func client() -> InferenceSessionsClient {
        let actor = self
        return InferenceSessionsClient(
            current: { _ in nil },
            observeStream: { _, _ in AsyncStream { $0.finish() } },
            withSession: { _, _ in },
            runInference: { command in
                try await actor.run(command.request)
            },
            resumeInference: { _ in throw InferenceSessionsError.sessionUnavailable(.llm) },
            cancelInference: { _ in }
        )
    }

    private func run(_ request: LlmInferenceRequest) throws -> LlmResponseResult {
        _ = request
        switch mode {
        case let .result(result):
            return result
        case let .error(error):
            throw error
        }
    }
}

private actor CancellableInferenceSessions {
    private let startedPair = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
    private let cancelledPair = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))

    nonisolated func client() -> InferenceSessionsClient {
        let actor = self
        return InferenceSessionsClient(
            current: { _ in nil },
            observeStream: { _, _ in AsyncStream { $0.finish() } },
            withSession: { _, _ in },
            runInference: { command in
                try await actor.run(command.request)
            },
            resumeInference: { _ in throw InferenceSessionsError.sessionUnavailable(.llm) },
            cancelInference: { _ in }
        )
    }

    func waitStarted() async {
        var iterator = startedPair.stream.makeAsyncIterator()
        _ = await iterator.next()
    }

    func waitCancelled() async {
        var iterator = cancelledPair.stream.makeAsyncIterator()
        _ = await iterator.next()
    }

    private func run(_ request: LlmInferenceRequest) async throws -> LlmResponseResult {
        _ = request
        startedPair.continuation.yield(())

        do {
            try await Task.sleep(for: .seconds(60))
            return .cancelled(
                ConversationResponseCancelledEvent(
                    conversationID: request.conversationID,
                    responseID: request.responseID,
                    updatedAt: Date()
                )
            )
        } catch is CancellationError {
            cancelledPair.continuation.yield(())
            throw CancellationError()
        }
    }
}
