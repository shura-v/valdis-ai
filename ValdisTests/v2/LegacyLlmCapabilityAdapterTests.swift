import XCTest
@testable import Valdis

final class LegacyLlmCapabilityAdapterTests: XCTestCase {
    func testListModelsEmitsProviderResponse() async throws {
        let provider = StubLLMProvider(models: ["llama", "mistral"])
        let capability = LegacyLlmCapabilityAdapter(
            descriptor: ProviderDescriptor(id: UUID(), kind: .ollama),
            provider: provider,
            eventBufferLimit: 8
        )

        let expectation = XCTestExpectation(description: "Received provider model list response")
        expectation.assertForOverFulfill = false
        let eventsTask = Task<[LlmSessionEvent], Never> {
            var collected: [LlmSessionEvent] = []
            for await event in capability.events() {
                collected.append(event)
                if case .providerModelListResponse = event {
                    expectation.fulfill()
                    break
                }
                if collected.count >= 2 { break }
                if Task.isCancelled { break }
            }
            return collected
        } 

        try await capability.listModels(LlmModelListRequest(requestID: UUID()))
        await fulfillment(of: [expectation], timeout: 1.0)
        eventsTask.cancel()
        let events = await eventsTask.value

        XCTAssertFalse(events.isEmpty)

        // If the first event is `.connected`, that's fine, but not required for this test
        if let first = events.first, case .connected = first {
            // OK
        }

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

        let provider = StubLLMProvider(models: ["llama"]) { _, _ in
            AsyncThrowingStream { continuation in
                let worker = Task<Void, Never> {
                    continuation.yield(.token(LLMStreamToken(textChunk: "Hello")))
                    continuation.yield(.token(LLMStreamToken(textChunk: " world")))
                    continuation.yield(.done)
                    continuation.finish()
                }
                continuation.onTermination = { _ in worker.cancel() }
            }
        }

        let capability = LegacyLlmCapabilityAdapter(
            descriptor: ProviderDescriptor(id: UUID(), kind: .ollama),
            provider: provider,
            eventBufferLimit: 8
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
        let provider = StubLLMProvider(models: ["llama"]) { _, _ in
            AsyncThrowingStream { continuation in
                let worker = Task<Void, Never> {
                    while Task.isCancelled == false {
                        try? await Task.sleep(nanoseconds: 10_000_000)
                        continuation.yield(.token(LLMStreamToken(textChunk: "tick")))
                    }
                    continuation.finish()
                }
                continuation.onTermination = { _ in worker.cancel() }
            }
        }

        let capability = LegacyLlmCapabilityAdapter(
            descriptor: ProviderDescriptor(id: UUID(), kind: .ollama),
            provider: provider,
            eventBufferLimit: 8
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
            prompt: "Cancel", modelID: "llama"
        )

        let createTask = Task<Void, Error> {
            try await capability.createResponse(request)
        }
        try await Task.sleep(nanoseconds: 50_000_000)
        try await capability.cancelResponse(LlmResponseCancellation(
            conversationID: request.conversationID,
            responseID: request.responseID
        ))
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
}

private final class StubLLMProvider: LLMProvider {
    private let models: [String]
    private let streamFactory: @Sendable (_ model: String, _ promptParts: [String]) -> AsyncThrowingStream<LLMStreamEvent, Error>

    init(
        models: [String],
        streamFactory: @escaping @Sendable (_ model: String, _ promptParts: [String]) -> AsyncThrowingStream<LLMStreamEvent, Error> = { _, _ in
            AsyncThrowingStream { continuation in
                continuation.finish()
            }
        }
    ) {
        self.models = models
        self.streamFactory = streamFactory
    }

    func probeConnection() async throws {}

    func listModels() async throws -> [String] {
        models
    }

    func startStreamingCompletion(model: String, promptParts: [String]) -> AsyncThrowingStream<LLMStreamEvent, Error> {
        streamFactory(model, promptParts)
    }

    func handleProviderResponseCreate(
        _ event: ProviderResponseCreateEvent,
        connectionId: UUID,
        context: LLMProviderRealtimeContext
    ) async {}
}
