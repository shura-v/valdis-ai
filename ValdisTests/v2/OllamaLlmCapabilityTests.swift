import XCTest
@testable import Valdis

final class OllamaLlmCapabilityTests: XCTestCase {
    func testListModelsReturnsSortedIDs() async throws {
        let modelsPayload = """
        {"models":[{"name":"mistral"},{"name":"llama"}]}
        """.data(using: .utf8)!

        let capability = OllamaLlmCapability(
            snapshot: ProviderSnapshot(
                id: UUID(),
                capability: .llm,
                kind: .ollama,
                label: "Test Ollama",
                baseURL: "http://localhost"
            ),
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

        let models = try await capability.listModels(LlmModelListRequest(requestID: UUID()))
        XCTAssertEqual(models, ["llama", "mistral"])
    }

    func testCreateResponseReturnsCompletedResult() async throws {
        let snapshot = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .ollama,
            label: "Test Ollama",
            baseURL: "http://localhost"
        )
        let chunks: [Data] = [
            #"{"response":"Hello"}"#.data(using: .utf8)!,
            #"{"response":" world","done":true}"#.data(using: .utf8)!
        ]

        let capability = OllamaLlmCapability(
            snapshot: snapshot,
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
                        Task {
                            for chunk in chunks {
                                continuation.yield(chunk)
                            }
                            continuation.finish()
                        }
                    }
                    return (stream, response)
                }
            ),
            dateProvider: { Date(timeIntervalSince1970: 0) },
            uuidProvider: { UUID(uuidString: "00000000-0000-0000-0000-000000000042")! }
        )

        let conversationID = UUID()
        let responseID = UUID()
        let messageID = UUID()
        let request = LlmInferenceRequest(
            conversationID: conversationID,
            responseID: responseID,
            requestID: UUID(),
            replyToMessageID: messageID,
            items: [ConversationItemsCreateEvent.Item(text: "Hi", id: messageID)],
            prompt: "Hi",
            modelID: "llama"
        )

        let result = try await capability.createResponse(request)
        guard case let .completed(message, completion) = result else {
            XCTFail("Expected completed result, got \(result)")
            return
        }

        XCTAssertEqual(message.conversationID, conversationID)
        XCTAssertEqual(message.role, .assistant)
        XCTAssertEqual(message.text, "Hello world")
        XCTAssertEqual(completion.conversationID, conversationID)
        XCTAssertEqual(completion.responseID, responseID)
    }

    func testCreateResponseCancellationReturnsCancelledResult() async throws {
        let snapshot = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .ollama,
            label: "Test Ollama",
            baseURL: "http://localhost"
        )
        let capability = OllamaLlmCapability(
            snapshot: snapshot,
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
                        let worker = Task {
                            while Task.isCancelled == false {
                                try? await Task.sleep(nanoseconds: 10_000_000)
                                continuation.yield(#"{"response":"tick"}"#.data(using: .utf8)!)
                            }
                            continuation.finish()
                        }
                        continuation.onTermination = { _ in worker.cancel() }
                    }
                    return (stream, response)
                }
            )
        )

        let conversationID = UUID()
        let responseID = UUID()
        let messageID = UUID()
        let request = LlmInferenceRequest(
            conversationID: conversationID,
            responseID: responseID,
            requestID: UUID(),
            replyToMessageID: messageID,
            items: [ConversationItemsCreateEvent.Item(text: "Cancel", id: messageID)],
            prompt: "Cancel",
            modelID: "llama"
        )

        async let result = capability.createResponse(request)
        try await Task.sleep(nanoseconds: 50_000_000)
        try await capability.cancelResponse(
            LlmResponseCancellation(
                conversationID: conversationID,
                responseID: responseID
            )
        )

        let outcome = try await result
        guard case let .cancelled(cancelled) = outcome else {
            XCTFail("Expected cancelled result, got \(outcome)")
            return
        }

        XCTAssertEqual(cancelled.conversationID, conversationID)
        XCTAssertEqual(cancelled.responseID, responseID)
    }

    func testCreateResponseCancellationBeforeTaskStartsStillCancels() async throws {
        let snapshot = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .ollama,
            label: "Test Ollama",
            baseURL: "http://localhost"
        )
        let didRequestStream = LockedValue(false)

        let capability = OllamaLlmCapability(
            snapshot: snapshot,
            networkClient: .init(
                data: { _ in
                    let response = HTTPURLResponse(
                        url: URL(string: "http://localhost")!,
                        statusCode: 200,
                        httpVersion: nil,
                        headerFields: nil
                    )!
                    return (Data(), response)
                },
                stream: { _ in
                    didRequestStream.set(true)
                    XCTFail("Stream should not start when cancellation precedes createResponse")
                    let response = HTTPURLResponse(
                        url: URL(string: "http://localhost")!,
                        statusCode: 200,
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

        let conversationID = UUID()
        let responseID = UUID()
        let messageID = UUID()
        let request = LlmInferenceRequest(
            conversationID: conversationID,
            responseID: responseID,
            requestID: UUID(),
            replyToMessageID: messageID,
            items: [ConversationItemsCreateEvent.Item(text: "Cancel", id: messageID)],
            prompt: "Cancel",
            modelID: "llama"
        )

        let resultTask = Task {
            try await Task.sleep(nanoseconds: 20_000_000)
            return try await capability.createResponse(request)
        }

        try await capability.cancelResponse(
            LlmResponseCancellation(
                conversationID: conversationID,
                responseID: responseID
            )
        )

        let outcome = try await resultTask.value
        guard case let .cancelled(cancelled) = outcome else {
            XCTFail("Expected cancelled result, got \(outcome)")
            return
        }

        XCTAssertFalse(didRequestStream.get())
        XCTAssertEqual(cancelled.conversationID, conversationID)
        XCTAssertEqual(cancelled.responseID, responseID)
    }

    func testLiveFactoryReturnsOllamaCapabilityForHTTPDescriptor() async throws {
        let snapshot = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .ollama,
            label: "Test Ollama",
            baseURL: "http://localhost"
        )

        let fallbackURL = URL(string: "http://localhost")!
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
            transportFactory: TransportFactory(http: { _ in StubRestConnection() })
        )

        let (capability, _) = try await factory.make(snapshot)
        XCTAssertTrue(capability is OllamaLlmCapability)
    }

    func testLiveFactoryReturnsServerBackedCapability() async throws {
        let snapshot = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .serverBacked,
            label: "Server-backed",
            baseURL: "wss://example.com"
        )

        let factory = LlmCapabilityFactory.live(
            transportFactory: TransportFactory(serverBackedRemote: { _ in StubWebSocketConnection() })
        )

        let (capability, _) = try await factory.make(snapshot)
        XCTAssertTrue(capability is ServerBackedLlmCapability)
    }
}

private struct StubRestConnection: RestConnection {
    let policy: SessionPolicy

    init(policy: SessionPolicy = SessionPolicy()) {
        self.policy = policy
    }

    func send(_ command: TransportCommand) async throws {
        _ = command
    }

    func events() -> AsyncStream<RealtimeSessionEvent> {
        AsyncStream<RealtimeSessionEvent> { continuation in
            continuation.finish()
        }
    }

    func provisioningEvents() -> AsyncStream<ProvisionEvent> {
        AsyncStream<ProvisionEvent> { continuation in
            continuation.finish()
        }
    }

    func cancel(id: TransportCancellation) {
        _ = id
    }

    func execute(_ command: RestCommand) async throws -> RealtimeSessionEvent? {
        _ = command
        return nil
    }

    func shutdown() async {}
}

private struct StubWebSocketConnection: WebSocketConnection {
    let policy: SessionPolicy

    init(policy: SessionPolicy = SessionPolicy()) {
        self.policy = policy
    }

    func send(_ command: TransportCommand) async throws {
        _ = command
    }

    func events() -> AsyncStream<RealtimeSessionEvent> {
        AsyncStream<RealtimeSessionEvent> { continuation in
            continuation.finish()
        }
    }

    func provisioningEvents() -> AsyncStream<ProvisionEvent> {
        AsyncStream<ProvisionEvent> { continuation in
            continuation.finish()
        }
    }

    func cancel(id: TransportCancellation) {
        _ = id
    }

    func shutdown() async {}
}
