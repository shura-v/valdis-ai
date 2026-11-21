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
                        toolName: NearbyPlacesTool.name,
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
            mode: .error(AppError.llmCapabilityUnavailable("provider missing"))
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
                            message: "This runtime is unavailable. Check that the selected runtime is supported and available, then try again.",
                            details: [
                                "app_error_code": "provider.capability_unavailable",
                                "provider_error": "capability_unavailable",
                                "provider_reason": "provider missing"
                            ]
                        ),
                        updatedAt: Date(timeIntervalSince1970: 1)
                    )
                )
            ]
        )
    }

    func testRunEventsSynthesizesFailureWhenStreamEndsWithoutTerminalEvent() async throws {
        let conversationID = UUID()
        let responseID = UUID()
        let now = Date(timeIntervalSince1970: 10)
        let sessions = EventStreamInferenceSessions(
            mode: .events(
                AsyncStream { continuation in
                    continuation.yield(
                        .textDelta(
                            InferenceTextDeltaEvent(
                                conversationID: conversationID,
                                responseID: responseID,
                                text: "partial",
                                updatedAt: now
                            )
                        )
                    )
                    continuation.finish()
                }
            )
        )
        let runner = makeRunner(inferenceSessions: sessions.client())

        let events = try await runner.runEvents(
            makeRequest(conversationID: conversationID, responseID: responseID)
        )

        let collected = await collect(events)
        XCTAssertEqual(collected.count, 2)
        guard case let .failed(payload) = collected.last else {
            return XCTFail("Expected synthesized failed terminal event, got \(collected)")
        }
        XCTAssertEqual(payload.conversationID, conversationID)
        XCTAssertEqual(payload.responseID, responseID)
        XCTAssertEqual(
            payload.error.details["app_error_code"],
            AppErrorCode.inference(.streamEndedEarly).stableCode
        )
    }

    func testStopDuringRegisteredApplePromptDiscardsLatePrompt() async throws {
        try await stopDuringRegisteredApplePrompt(result: StatefulPrompt(instructions: nil, userText: "Запрос"))
    }

    func testStopDuringRegisteredApplePromptDiscardsLateAssemblyFailure() async throws {
        try await stopDuringRegisteredApplePrompt(result: nil)
    }

    private func stopDuringRegisteredApplePrompt(result: StatefulPrompt?) async throws {
        let conversationID = UUID(), responseID = UUID()
        let entered = expectation(description: "Зарегистрированный ход собирает Apple prompt")
        let release = LockedValue<CheckedContinuation<Void, Never>?>(nil)
        let assembler = GatedApplePromptAssembler {
            await withCheckedContinuation { release.set($0); entered.fulfill() }
            return result
        }
        let state = makeSessionState(provider: makeProviderSnapshot(kind: .apple))
        let acquisitions = LockedValue(0)
        let runner = makeRunner(inferenceSessions: .init(withSession: { _, body in
            acquisitions.withValue { $0 += 1 }
            try await body(makeTestLlmSession(for: state), state)
        }), statefulPromptAssembler: assembler)
        var request = makeRequest(conversationID: conversationID, responseID: responseID)
        request.session = state
        let events = try await runner.runEvents(request)
        await fulfillment(of: [entered], timeout: 5)
        await runner.runtimeStore.cancelInference(conversationId: conversationID, responseID: responseID)
        try XCTUnwrap(release.get()).resume()

        let collected = await collect(events)
        let owner = await runner.runtimeStore.activeResponseID(for: conversationID)
        XCTAssertEqual(collected, [.cancelled(.init(conversationID: conversationID, responseID: responseID, updatedAt: Date(timeIntervalSince1970: 1)))])
        XCTAssertEqual(acquisitions.get(), 0, "Отменённый ход не должен передавать prompt провайдеру")
        XCTAssertNil(owner)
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
        XCTAssertEqual(collected.count, 1)
        guard case let .cancelled(payload) = collected.last else {
            return XCTFail("Expected cancelled terminal event, got \(collected)")
        }
        XCTAssertEqual(payload.conversationID, conversationID)
        XCTAssertEqual(payload.responseID, responseID)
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

    private func makeRunner(
        inferenceSessions: InferenceSessionsClient,
        statefulPromptAssembler: any StatefulPromptAssembling = StatefulPromptAssemblerPassthrough()
    ) -> InferenceRunner {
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
            statefulPromptAssembler: statefulPromptAssembler
        )
    }

    private func collectTerminalResult(
        from events: AsyncStream<InferenceEvent>
    ) async -> LlmResponseResult? {
        await LlmResponseResult.collect(from: events)
    }

    private func makeRequest(
        conversationID: UUID,
        responseID: UUID
    ) -> InferenceRequest {
        let provider = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .http,
            label: "HTTP",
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
            promptMode: .text,
            tools: [ClientToolRegistry.currentDateTime.definition(enabled: true)]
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

private struct GatedApplePromptAssembler: StatefulPromptAssembling {
    let assemble: @Sendable () async -> StatefulPrompt?

    func assembleStatefulPrompt(for request: InferenceRequest, mode: PromptMode, inferenceId: UUID) async -> StatefulPrompt? {
        await assemble()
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
    func sendConversationDeleted(conversationId: UUID) async {}
    func broadcastToAllConnections(_ event: any RealtimeEvent) async {}
    func sendError(appError: AppError, ws: WebSocket?, conversationId: UUID?, requestId: String?, fallbackDetails: [String: String]) async {}
}

private actor CapturingEventEmitter: RealtimeEventEmitting {
    private var created: [MessageDTO] = []

    func sendMessageIgnored(id: UUID) async {}

    func sendMessageCreated(_ dto: MessageDTO, conversationId: UUID) async throws {
        created.append(dto)
    }

    func sendMessageUpdated(_ dto: MessageDTO, conversationId: UUID) async throws {}
    func sendConversationDeleted(conversationId: UUID) async {}
    func broadcastToAllConnections(_ event: any RealtimeEvent) async {}
    func sendError(appError: AppError, ws: WebSocket?, conversationId: UUID?, requestId: String?, fallbackDetails: [String: String]) async {}

    func createdMessages() -> [MessageDTO] {
        created
    }
}

private actor EventStreamInferenceSessions {
    enum Mode: Sendable {
        case result(LlmResponseResult)
        case events(AsyncStream<InferenceEvent>)
        case error(any Error & Sendable)
    }

    private let sessionState: SessionState
    private let session: LlmSession

    init(mode: Mode) {
        let provider = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .http,
            label: "HTTP",
            baseURL: ""
        )
        self.sessionState = SessionState(
            capability: .llm,
            provider: provider,
            phase: .connected
        )
        self.session = LlmSession(
            snapshot: provider,
            capability: EventStreamTestCapability(mode: mode),
            policy: SessionPolicy()
        )
    }

    nonisolated func client() -> InferenceSessionsClient {
        let actor = self
        return InferenceSessionsClient(
            current: { _ in await actor.sessionStateValue() },
            observeStream: { _, _ in AsyncStream { $0.finish() } },
            withSession: { _, body in
                let session = await actor.sessionValue()
                let state = await actor.sessionStateValue()
                try await body(session, state)
            },
            runInferenceEvents: { _ in throw AppError.inferenceSessionUnavailable(nil, capability: .llm) },
            resumeInferenceEvents: { _ in throw AppError.inferenceSessionUnavailable(nil, capability: .llm) },
            cancelInference: { _ in }
        )
    }

    private func sessionValue() -> LlmSession { session }
    private func sessionStateValue() -> SessionState { sessionState }
}

private actor CancellableInferenceSessions {
    private let startedPair = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
    private let cancelledPair = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
    private let sessionState: SessionState
    private let session: LlmSession

    init() {
        let provider = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .http,
            label: "HTTP",
            baseURL: ""
        )
        self.sessionState = SessionState(
            capability: .llm,
            provider: provider,
            phase: .connected
        )
        self.session = LlmSession(
            snapshot: provider,
            capability: CancellableTestCapability(
                startedContinuation: startedPair.continuation,
                cancelledContinuation: cancelledPair.continuation
            ),
            policy: SessionPolicy()
        )
    }

    nonisolated func client() -> InferenceSessionsClient {
        let actor = self
        return InferenceSessionsClient(
            current: { _ in await actor.sessionStateValue() },
            observeStream: { _, _ in AsyncStream { $0.finish() } },
            withSession: { _, body in
                let session = await actor.sessionValue()
                let state = await actor.sessionStateValue()
                try await body(session, state)
            },
            runInferenceEvents: { _ in throw AppError.inferenceSessionUnavailable(nil, capability: .llm) },
            resumeInferenceEvents: { _ in throw AppError.inferenceSessionUnavailable(nil, capability: .llm) },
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

    private func sessionValue() -> LlmSession { session }
    private func sessionStateValue() -> SessionState { sessionState }
}

private struct EventStreamTestCapability: LlmCapability {
    let mode: EventStreamInferenceSessions.Mode

    var modelProvisioning: ModelProvisioning? { nil }
    var conversationsFacet: LlmConversationsFacet? { nil }

    func listModels(_ request: LlmModelListRequest) async throws -> [LlmModel] {
        _ = request
        return []
    }

    func createResponseEvents(_ request: LlmInferenceRequest) async throws -> AsyncStream<InferenceEvent> {
        _ = request
        switch mode {
        case let .result(result):
            return result.stream()
        case let .events(events):
            return events
        case let .error(error):
            throw error
        }
    }

    func cancelResponse(_ cancellation: LlmResponseCancellation) async throws {
        _ = cancellation
    }
}

private struct CancellableTestCapability: LlmCapability {
    let startedContinuation: AsyncStream<Void>.Continuation
    let cancelledContinuation: AsyncStream<Void>.Continuation

    var modelProvisioning: ModelProvisioning? { nil }
    var conversationsFacet: LlmConversationsFacet? { nil }

    func listModels(_ request: LlmModelListRequest) async throws -> [LlmModel] {
        _ = request
        return []
    }

    func createResponseEvents(_ request: LlmInferenceRequest) async throws -> AsyncStream<InferenceEvent> {
        _ = request
        return AsyncStream { continuation in
            startedContinuation.yield(())
            let task = Task<Void, Never> {
                do {
                    try await Task.sleep(for: .seconds(60))
                    continuation.finish()
                } catch is CancellationError {
                    cancelledContinuation.yield(())
                    continuation.finish()
                } catch {
                    continuation.finish()
                }
            }
            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }

    func cancelResponse(_ cancellation: LlmResponseCancellation) async throws {
        _ = cancellation
    }
}
