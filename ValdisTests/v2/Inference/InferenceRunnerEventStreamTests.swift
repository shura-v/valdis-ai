import XCTest
@testable import Valdis
import Vapor

final class InferenceRunnerEventStreamTests: XCTestCase {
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
