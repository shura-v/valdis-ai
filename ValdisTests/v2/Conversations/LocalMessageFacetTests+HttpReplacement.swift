import Logging
import XCTest
@testable import Valdis

extension LocalMessageFacetTests {
    func testDelayedRequestForPreviousProviderCannotReplaceWaitingOrStreamingHttpTurn() async throws {
        let storage = try Storage.makeInMemoryTestStorage(), runtime = ConversationRuntimeStore(), emitter = TestEventEmitter()
        let provider = makeProviderSnapshot(kind: .http), state = makeSessionState(provider: provider)
        var previous = provider
        previous.baseURL = "https://previous.invalid/v1"
        let transport = AnyLanguageModelFixtureTransport(responses: [AnyLanguageModelFixtureAPI.completions.finalResponse])
        let http = HttpLlmCapability(configuration: try .init(apiType: .completions, baseURL: provider.baseURL), transport: transport, runtimeStore: runtime)
        let session = LlmSession(snapshot: provider, capability: http, policy: .init())
        let prompt = StatelessPromptContext(promptOrchestrator: .testValue, promptConfigResolver: { _, _ in nil }, languageResolver: { "en" },
                                            defaultSummarizer: nil, conversationRepo: storage.conversations, messageRepo: storage.messages,
                                            eventEmitter: emitter, idGenerator: .live, dateProvider: .live, logger: .init(label: "Tests.HttpReplacement"))
        let waiting = expectation(description: "B ожидает сессию"), streaming = expectation(description: "B готовит запрос")
        let acquired = AsyncStream<Void>.makeStream(), prepared = AsyncStream<Void>.makeStream()
        defer { acquired.continuation.finish(); prepared.continuation.finish() }
        let acquisitions = LockedValue(0)
        let facet = LocalMessageFacet(
            conversationRepo: storage.conversations, messageRepo: storage.messages, inferenceRunner: InferenceRunnerStub(),
            promptContext: prompt, eventEmitter: emitter, runtimeStore: runtime, dateProvider: .live,
            inferenceSessions: .init(withSession: { _, body in
                if acquisitions.withValue({ $0 += 1; return $0 }) == 1 {
                    waiting.fulfill()
                    for await _ in acquired.stream {}
                }
                try await body(session, state)
            }), toolCatalog: .init(snapshot: { _, _ in
                streaming.fulfill()
                for await _ in prepared.stream {}
                return []
            }, observeChanges: { AsyncStream { $0.finish() } })
        )
        let id = UUID(), response = UUID()
        let b = Task {
            try await facet.submit(.init(conversationID: id, items: [.init(text: "Вопрос", id: UUID())], model: "fixture",
                                         params: nil, source: .ui, responseID: response, expectedProvider: provider))
        }
        for checkpoint in [waiting, streaming] {
            await fulfillment(of: [checkpoint], timeout: 3)
            do {
                try await facet.submit(.init(conversationID: id, items: [.init(text: "Позднее сообщение", id: UUID())], model: "old",
                                             params: nil, source: .ui, expectedProvider: previous))
                XCTFail("Запрос A должен быть отклонён")
            } catch let error as AppError { XCTAssertEqual(error.code, .provider(.unavailable)) }
            acquired.continuation.finish()
        }
        let owner = await runtime.activeResponseID(for: id)
        XCTAssertEqual(owner, response)
        prepared.continuation.finish()
        try await b.value
        let states = await emitter.stateChanges.map(\.state)
        XCTAssertEqual(states, [.streaming, .idle])
        XCTAssertEqual(transport.requests.count, 1)
    }

    func testFailedDeletionOfWaitingHttpReplacementEndsInheritedStreaming() async throws {
        try await exerciseWaitingHttpReplacement(interruptedBy: .failedDeletion)
    }

    func testTornDownSessionForHttpReplacementEndsInheritedStreaming() async throws {
        try await exerciseWaitingHttpReplacement(interruptedBy: .sessionTeardown)
    }

    private enum ReplacementInterruption { case failedDeletion, sessionTeardown }

    private func exerciseWaitingHttpReplacement(interruptedBy interruption: ReplacementInterruption) async throws {
        let storage = try Storage.makeInMemoryTestStorage()
        let runtime = ConversationRuntimeStore(), emitter = TestEventEmitter()
        let provider = makeProviderSnapshot(kind: .http), state = makeSessionState(provider: provider)
        let transport = AnyLanguageModelFixtureTransport(responses: [AnyLanguageModelFixtureAPI.completions.finalResponse])
        let http = HttpLlmCapability(
            configuration: try .init(apiType: .completions, baseURL: provider.baseURL),
            transport: transport, runtimeStore: runtime
        )
        let session = LlmSession(snapshot: provider, capability: http, policy: .init())
        let prompt = StatelessPromptContext(
            promptOrchestrator: .testValue, promptConfigResolver: { _, _ in nil }, languageResolver: { "en" },
            defaultSummarizer: nil, conversationRepo: storage.conversations, messageRepo: storage.messages,
            eventEmitter: emitter, idGenerator: .live, dateProvider: .live, logger: .init(label: "Tests.HttpReplacement")
        )
        let preparing = expectation(description: "A вошёл в streaming и читает каталог")
        let waiting = expectation(description: "B ждёт уже выбранную сессию")
        let releaseA = AsyncStream<Void>.makeStream(), releaseB = AsyncStream<Void>.makeStream()
        let acquisitions = LockedValue(0)
        defer { releaseA.continuation.finish(); releaseB.continuation.finish() }
        let facet = LocalMessageFacet(
            conversationRepo: storage.conversations, messageRepo: storage.messages, inferenceRunner: InferenceRunnerStub(),
            promptContext: prompt, eventEmitter: emitter, runtimeStore: runtime, dateProvider: .live,
            inferenceSessions: .init(withSession: { _, body in
                if acquisitions.withValue({ $0 += 1; return $0 }) == 2 {
                    waiting.fulfill()
                    var gate = releaseB.stream.makeAsyncIterator()
                    _ = await gate.next()
                }
                try await body(session, state)
            }),
            toolCatalog: .init(snapshot: { _, _ in
                preparing.fulfill()
                var gate = releaseA.stream.makeAsyncIterator()
                _ = await gate.next()
                return []
            }, observeChanges: { AsyncStream { $0.finish() } })
        )

        let request = LocalMessageRequest(
            conversationID: UUID(), items: [.init(text: "Исходный вопрос", id: UUID())],
            model: "fixture", params: nil, source: .ui
        )
        let a = Task { try await facet.submit(request) }
        await fulfillment(of: [preparing], timeout: 3)
        let b = Task { try await facet.startResponse(request) }
        await fulfillment(of: [waiting], timeout: 3)
        releaseA.continuation.finish()
        try await a.value
        let inherited = try await storage.conversations.snapshot(request.conversationID)
        XCTAssertEqual(inherited?.state, .streaming)

        switch interruption {
        case .failedDeletion:
            do {
                try await facet.withConversationDeletion(request.conversationID) {
                    throw AppError(code: .storage(.conversationDeleteFailed))
                }
                XCTFail("Ошибка удаления должна дойти до вызывающего кода")
            } catch let error as AppError { XCTAssertEqual(error.code, .storage(.conversationDeleteFailed)) }
        case .sessionTeardown:
            await session.teardown()
        }
        releaseB.continuation.finish()
        do {
            try await b.value
            XCTFail("Отозванный ход B должен завершиться отменой")
        } catch is CancellationError {}
        let states = await emitter.stateChanges.map(\.state)
        let snapshot = try await storage.conversations.snapshot(request.conversationID)
        XCTAssertEqual(snapshot?.state, .idle)
        XCTAssertEqual(states, [.streaming, .idle])
        XCTAssertTrue(transport.requests.isEmpty)
    }
}
