import XCTest
@testable import Valdis

final class OllamaLlmCapabilityTests: XCTestCase {
    func testListModelsEmitsProviderResponse() async throws {
        let expectation = XCTestExpectation(description: "Received provider model list response")
        expectation.assertForOverFulfill = false

        let modelsPayload = """
        {"models":[{"name":"mistral"},{"name":"llama"}]}
        """.data(using: .utf8)!

        let capability = OllamaLlmCapability(
            descriptor: ProviderDescriptor(id: UUID(), kind: .ollama, baseURL: "http://localhost"),
            networkClient: .init(
                data: { request in
                    XCTAssertEqual(request.url?.path, "/api/tags")
                    let response = HTTPURLResponse(
                        url: request.url!,
                        statusCode: 200,
                        httpVersion: nil,
                        headerFields: nil
                    )!
                    return (modelsPayload, response)
                },
                stream: { _ in
                    XCTFail("Stream should not be requested for listModels")
                    let response = HTTPURLResponse(
                        url: URL(string: "http://localhost")!,
                        statusCode: 500,
                        httpVersion: nil,
                        headerFields: nil
                    )!
                    let stream = AsyncThrowingStream<Data, Error> { continuation in
                        continuation.finish()
                    }
                    return (stream, response)
                }
            )
        )

        let eventsTask = Task<[LlmSessionEvent], Never> {
            var collected: [LlmSessionEvent] = []
            for await event in capability.events() {
                collected.append(event)
                if case .providerModelListResponse = event {
                    expectation.fulfill()
                    break
                }
                if collected.count >= 2 { break }
            }
            return collected
        }

        try await capability.listModels(LlmModelListRequest(requestID: UUID()))
        await fulfillment(of: [expectation], timeout: 1.0)
        eventsTask.cancel()
        let events = await eventsTask.value

        XCTAssertFalse(events.isEmpty)
        if let first = events.first, case .connected = first { }

        guard let last = events.last else {
            XCTFail("No events emitted")
            return
        }

        if case let .providerModelListResponse(response) = last {
            let ids = response.models.map(\.id)
            XCTAssertEqual(Set(ids), Set(["llama", "mistral"]))
        } else {
            XCTFail("Expected provider model list response event")
        }
    }

    func testCreateResponseEmitsLifecycleEvents() async throws {
        let expectation = XCTestExpectation(description: "Collected response events")
        expectation.expectedFulfillmentCount = 1

        let streamLines: [Data] = [
            "{\"response\":\"Hello\"}".data(using: .utf8)!,
            "{\"response\":\" world\",\"done\":true}".data(using: .utf8)!
        ]

        let capability = OllamaLlmCapability(
            descriptor: ProviderDescriptor(id: UUID(), kind: .ollama, baseURL: "http://localhost"),
            networkClient: .init(
                data: { _ in
                    XCTFail("listModels should not be called")
                    let response = HTTPURLResponse(
                        url: URL(string: "http://localhost")!,
                        statusCode: 200,
                        httpVersion: nil,
                        headerFields: nil
                    )!
                    return (Data(), response)
                },
                stream: { request in
                    XCTAssertEqual(request.url?.path, "/api/generate")
                    let response = HTTPURLResponse(
                        url: request.url!,
                        statusCode: 200,
                        httpVersion: nil,
                        headerFields: nil
                    )!
                    let stream = AsyncThrowingStream<Data, Error> { continuation in
                        let worker = Task<Void, Never> {
                            for line in streamLines {
                                continuation.yield(line)
                            }
                            continuation.finish()
                        }
                        continuation.onTermination = { _ in worker.cancel() }
                    }
                    return (stream, response)
                }
            )
        )

        let stream = capability.events()
        let collector = Task<[LlmSessionEvent], Never> {
            var collected: [LlmSessionEvent] = []
            for await event in stream {
                collected.append(event)
                if collected.count == 4 {
                    expectation.fulfill()
                    break
                }
            }
            return collected
        }

        let request = LlmInferenceRequest(
            conversationID: UUID(),
            responseID: UUID(),
            prompt: "Hi",
            modelID: "llama"
        )
        try await capability.createResponse(request)

        await fulfillment(of: [expectation], timeout: 1.0)
        let events = await collector.value

        XCTAssertEqual(events.count, 4)
        XCTAssertEqual(events[0], .connected)

        guard events.count >= 4 else { return }

        if case let .responseCreated(created) = events[1] {
            XCTAssertEqual(created.conversationID, request.conversationID)
            XCTAssertEqual(created.responseID, request.responseID)
            XCTAssertEqual(created.model, request.modelID)
        } else {
            XCTFail("Expected response created event")
        }

        if case let .messageCreated(message) = events[2] {
            XCTAssertEqual(message.conversationID, request.conversationID)
            XCTAssertEqual(message.role, .assistant)
            XCTAssertEqual(message.text, "Hello world")
        } else {
            XCTFail("Expected message created event")
        }

        if case let .responseCompleted(completed) = events[3] {
            XCTAssertEqual(completed.conversationID, request.conversationID)
            XCTAssertEqual(completed.responseID, request.responseID)
        } else {
            XCTFail("Expected response completed event")
        }
    }

    func testCancelResponseEmitsCancelledEvent() async throws {
        let descriptor = ProviderDescriptor(id: UUID(), kind: .ollama, baseURL: "http://localhost")

        let capability = OllamaLlmCapability(
            descriptor: descriptor,
            networkClient: .init(
                data: { _ in
                    XCTFail("listModels should not be called")
                    let response = HTTPURLResponse(
                        url: URL(string: "http://localhost")!,
                        statusCode: 200,
                        httpVersion: nil,
                        headerFields: nil
                    )!
                    return (Data(), response)
                },
                stream: { request in
                    XCTAssertEqual(request.url?.path, "/api/generate")
                    let response = HTTPURLResponse(
                        url: request.url!,
                        statusCode: 200,
                        httpVersion: nil,
                        headerFields: nil
                    )!
                    let stream = AsyncThrowingStream<Data, Error> { continuation in
                        let worker = Task<Void, Never> {
                            while Task.isCancelled == false {
                                try? await Task.sleep(nanoseconds: 10_000_000)
                                continuation.yield("{\"response\":\"tick\"}".data(using: .utf8)!)
                            }
                            continuation.finish()
                        }
                        continuation.onTermination = { _ in worker.cancel() }
                    }
                    return (stream, response)
                }
            )
        )

        let stream = capability.events()
        let collector = Task<[LlmSessionEvent], Never> {
            var collected: [LlmSessionEvent] = []
            for await event in stream {
                collected.append(event)
                if collected.count == 3 {
                    break
                }
            }
            return collected
        }

        let request = LlmInferenceRequest(
            conversationID: UUID(),
            responseID: UUID(),
            prompt: "Cancel",
            modelID: "llama"
        )

        let createTask = Task<Void, Error> {
            try await capability.createResponse(request)
        }
        try await Task.sleep(nanoseconds: 50_000_000)
        try await capability.cancelResponse(
            LlmResponseCancellation(
                conversationID: request.conversationID,
                responseID: request.responseID
            )
        )
        _ = await createTask.result

        let events = await collector.value
        XCTAssertEqual(events.count, 3)
        XCTAssertEqual(events[0], .connected)

        if case let .responseCreated(created) = events[1] {
            XCTAssertEqual(created.responseID, request.responseID)
        } else {
            XCTFail("Expected response created event")
        }

        if case let .responseCancelled(cancelled) = events[2] {
            XCTAssertEqual(cancelled.responseID, request.responseID)
        } else {
            XCTFail("Expected response cancelled event")
        }
    }

    func testLiveFactoryReturnsOllamaCapabilityForHTTPDescriptor() async throws {
        let descriptor = ProviderDescriptor(
            id: UUID(),
            kind: .ollama,
            baseURL: "http://localhost",
            connectionType: .http
        )

        let fallbackURL = URL(string: "http://localhost")!
        let legacyInvoked = LockedValue(false)
        let factory = LlmCapabilityFactory.live(
            networkClient: .init(
                data: { request in
                    XCTFail("Unexpected data request: \(String(describing: request.url))")
                    let response = HTTPURLResponse(
                        url: request.url ?? fallbackURL,
                        statusCode: 500,
                        httpVersion: nil,
                        headerFields: nil
                    )!
                    return (Data(), response)
                },
                stream: { request in
                    XCTFail("Unexpected stream request: \(String(describing: request.url))")
                    let response = HTTPURLResponse(
                        url: request.url ?? fallbackURL,
                        statusCode: 500,
                        httpVersion: nil,
                        headerFields: nil
                    )!
                    let stream = AsyncThrowingStream<Data, Error> { continuation in
                        continuation.finish()
                    }
                    return (stream, response)
                }
            ),
            eventBufferLimit: 4,
            legacyProviderFactory: { descriptor in
                legacyInvoked.set(true)
                XCTFail("Legacy provider factory should not be called for HTTP descriptor: \(descriptor.kind.rawValue)")
                return StubLegacyProvider()
            }
        )

        let capability = try await factory.make(descriptor)
        XCTAssertTrue(capability is OllamaLlmCapability)
        XCTAssertFalse(legacyInvoked.get())
    }

    func testLiveFactoryFallsBackToLegacyAdapterForUnsupportedDescriptor() async throws {
        let descriptor = ProviderDescriptor(
            id: UUID(),
            kind: .serverBacked,
            baseURL: "wss://example.com",
            connectionType: .serverBacked
        )

        let stubProvider = StubLegacyProvider()
        let invocationState = LegacyProviderFactoryState()
        let factory = LlmCapabilityFactory.live(
            eventBufferLimit: 5,
            legacyProviderFactory: { incoming in
                Task<Void, Never> {
                    await invocationState.recordInvocation(descriptor: incoming)
                }
                return stubProvider
            }
        )

        let capability = try await factory.make(descriptor)
        let invocation = await invocationState.nextInvocation()
        XCTAssertEqual(invocation.kind, descriptor.kind)
        XCTAssertEqual(invocation.connectionType, descriptor.connectionType)
        XCTAssertTrue(capability is LegacyLlmCapabilityAdapter)
    }
}

private struct StubLegacyProvider: LLMProvider {
    func probeConnection() async throws {}

    func listModels() async throws -> [String] { [] }

    func startStreamingCompletion(
        model: String,
        promptParts: [String]
    ) -> AsyncThrowingStream<LLMStreamEvent, Error> {
        AsyncThrowingStream { continuation in
            continuation.finish()
        }
    }

    func handleProviderResponseCreate(
        _ event: ProviderResponseCreateEvent,
        connectionId: UUID,
        context: LLMProviderRealtimeContext
    ) async {}
}

private actor LegacyProviderFactoryState {
    private var invocations: [ProviderDescriptor] = []
    private var waiters: [CheckedContinuation<ProviderDescriptor, Never>] = []

    func recordInvocation(descriptor: ProviderDescriptor) {
        if let continuation = waiters.popLast() {
            continuation.resume(returning: descriptor)
        } else {
            invocations.append(descriptor)
        }
    }

    func nextInvocation() async -> ProviderDescriptor {
        if let descriptor = invocations.popLast() {
            return descriptor
        }

        return await withCheckedContinuation { (continuation: CheckedContinuation<ProviderDescriptor, Never>) in
            waiters.append(continuation)
        }
    }
}
