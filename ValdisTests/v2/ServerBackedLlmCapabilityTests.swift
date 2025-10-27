@testable import Valdis
import XCTest

final class ServerBackedLlmCapabilityTests: XCTestCase {
    func testHappyPathStream() async throws {
        let policy = SessionPolicy(eventBufferLimit: 8)
        let transport = TestWebSocketTransport(policy: policy)
        let rest = TestRestConnection(policy: policy)
        let factory = TransportFactory(
            serverBackedRemote: { _ in transport },
            http: { _ in rest }
        )
        let descriptor = ProviderDescriptor(
            id: UUID(),
            kind: .serverBacked,
            baseURL: "https://example.com",
            storageKind: .remote,
            connectionType: .serverBacked
        )
        let capability = try ServerBackedLlmCapability(
            descriptor: descriptor,
            transportFactory: factory,
            policy: policy,
            keychain: .init { _ in "token" },
            dateProvider: { Date(timeIntervalSince1970: 0) },
            uuidProvider: { UUID(uuidString: "00000000-0000-0000-0000-000000000001")! }
        )

        var iterator = capability.events().makeAsyncIterator()

        let request = LlmInferenceRequest(
            conversationID: UUID(uuidString: "00000000-0000-0000-0000-000000000010")!,
            responseID: UUID(uuidString: "00000000-0000-0000-0000-000000000011")!,
            prompt: "Hello",
            modelID: "gpt-test"
        )
        try await capability.createResponse(request)

        let first = await iterator.next()
        let second = await iterator.next()
        XCTAssertEqual(first, .connected)
        if case let .responseCreated(created)? = second {
            XCTAssertEqual(created.conversationID, request.conversationID)
            XCTAssertEqual(created.responseID, request.responseID)
            XCTAssertEqual(created.model, request.modelID)
        } else {
            XCTFail("Expected responseCreated event")
        }

        let messageEvent = ServerBackedSessionEvent.message(
            .llm(
                .messageCreated(
                    ServerBackedLLMMessageCreatedEvent(
                        conversationID: request.conversationID,
                        messageID: UUID(uuidString: "00000000-0000-0000-0000-000000000012")!,
                        seq: 0,
                        role: .assistant,
                        text: "world",
                        createdAt: Date(timeIntervalSince1970: 1),
                        updatedAt: Date(timeIntervalSince1970: 1)
                    )
                )
            )
        )
        await transport.yield(messageEvent)

        let completionEvent = ServerBackedSessionEvent.message(
            .llm(
                .responseCompleted(
                    ServerBackedLLMResponseCompletedEvent(
                        conversationID: request.conversationID,
                        responseID: request.responseID,
                        updatedAt: Date(timeIntervalSince1970: 2)
                    )
                )
            )
        )
        await transport.yield(completionEvent)

        let third = await iterator.next()
        let fourth = await iterator.next()

        if case let .messageCreated(message)? = third {
            XCTAssertEqual(message.text, "world")
        } else {
            XCTFail("Expected messageCreated event")
        }

        if case let .responseCompleted(completed)? = fourth {
            XCTAssertEqual(completed.responseID, request.responseID)
        } else {
            XCTFail("Expected responseCompleted event")
        }

        let recordedCommands = await rest.recordedCommands()
        XCTAssertEqual(recordedCommands.count, 1)
        let createCommand = try XCTUnwrap(recordedCommands.first)
        XCTAssertEqual(createCommand.method, .post)
        XCTAssertEqual(createCommand.path, "/v1/llm/responses")
    }

    func testTransportErrorFinishesStream() async throws {
        let policy = SessionPolicy(eventBufferLimit: 4)
        let transport = TestWebSocketTransport(policy: policy)
        let rest = TestRestConnection(policy: policy)
        let factory = TransportFactory(
            serverBackedRemote: { _ in transport },
            http: { _ in rest }
        )
        let descriptor = ProviderDescriptor(
            id: UUID(),
            kind: .serverBacked,
            storageKind: .remote,
            connectionType: .serverBacked
        )
        let capability = try ServerBackedLlmCapability(
            descriptor: descriptor,
            transportFactory: factory,
            policy: policy
        )

        var iterator = capability.events().makeAsyncIterator()

        await transport.yield(
            .failure(
                ServerBackedSessionFailure(
                    error: ServerBackedErrorEvent(message: "boom")
                )
            )
        )

        let first = await iterator.next()
        let second = await iterator.next()
        XCTAssertEqual(first, .connected)
        if case let .error(error)? = second {
            XCTAssertEqual(error.message, "boom")
        } else {
            XCTFail("Expected error event")
        }

        let finished = await iterator.next()
        XCTAssertNil(finished)
    }

    func testCancelResponseSendsRestCommandAndCancelsTransport() async throws {
        let policy = SessionPolicy(eventBufferLimit: 4)
        let transport = TestWebSocketTransport(policy: policy)
        let rest = TestRestConnection(policy: policy)
        let factory = TransportFactory(
            serverBackedRemote: { _ in transport },
            http: { _ in rest }
        )
        let descriptor = ProviderDescriptor(
            id: UUID(),
            kind: .serverBacked,
            storageKind: .remote,
            connectionType: .serverBacked
        )
        let capability = try ServerBackedLlmCapability(
            descriptor: descriptor,
            transportFactory: factory,
            policy: policy
        )

        _ = capability.events()

        let request = LlmInferenceRequest(
            conversationID: UUID(),
            responseID: UUID(),
            prompt: "Hello",
            modelID: "gpt"
        )
        try await capability.createResponse(request)

        let cancellation = LlmResponseCancellation(
            conversationID: request.conversationID,
            responseID: request.responseID
        )
        try await capability.cancelResponse(cancellation)

        let recordedRest = await rest.recordedCommands()
        XCTAssertEqual(recordedRest.count, 2)
        let cancelCommand = try XCTUnwrap(recordedRest.last)
        XCTAssertEqual(cancelCommand.method, .delete)
        XCTAssertEqual(cancelCommand.path, "/v1/llm/responses/\(request.responseID.uuidString)")

        let cancellations = await transport.cancelled()
        XCTAssertEqual(cancellations.count, 1)
        if case .command = cancellations[0] {
            // Expected cancellation routed to transport
        } else {
            XCTFail("Expected command cancellation")
        }
    }

    func testReconnectEvents() async throws {
        let policy = SessionPolicy(eventBufferLimit: 4)
        let transport = TestWebSocketTransport(policy: policy)
        let rest = TestRestConnection(policy: policy)
        let factory = TransportFactory(
            serverBackedRemote: { _ in transport },
            http: { _ in rest }
        )
        let descriptor = ProviderDescriptor(
            id: UUID(),
            kind: .serverBacked,
            storageKind: .remote,
            connectionType: .serverBacked
        )
        let capability = try ServerBackedLlmCapability(
            descriptor: descriptor,
            transportFactory: factory,
            policy: policy
        )

        var iterator = capability.events().makeAsyncIterator()

        await transport.yield(
            .disconnected(
                ServerBackedSessionDisconnection(reason: "timeout", willRetry: true)
            )
        )
        await transport.yield(.connected)

        _ = await iterator.next()
        let second = await iterator.next()
        let third = await iterator.next()

        if case let .disconnected(disconnect)? = second {
            XCTAssertEqual(disconnect.reason, "timeout")
            XCTAssertTrue(disconnect.willRetry)
        } else {
            XCTFail("Expected disconnected event")
        }
        XCTAssertEqual(third, .connected)
    }

    func testConversationsFacetUsesRestTransport() async throws {
        let policy = SessionPolicy(eventBufferLimit: 4)
        let transport = TestWebSocketTransport(policy: policy)
        let rest = TestRestConnection(policy: policy)
        let factory = TransportFactory(
            serverBackedRemote: { _ in transport },
            http: { _ in rest }
        )
        let descriptor = ProviderDescriptor(
            id: UUID(),
            kind: .serverBacked,
            storageKind: .remote,
            connectionType: .serverBacked
        )
        let capability = try ServerBackedLlmCapability(
            descriptor: descriptor,
            transportFactory: factory,
            policy: policy,
            keychain: .init { _ in "token" }
        )

        let facet = try XCTUnwrap(capability.conversationsFacet as? ServerBackedConversationsFacet)

        let conversationID = UUID()
        try await facet.createConversation(id: conversationID, title: "A")
        try await facet.editConversation(id: conversationID, title: "B")
        try await facet.deleteConversation(id: conversationID)

        let commands = await rest.recordedCommands()
        XCTAssertEqual(commands.map(\.method), [.post, .patch, .delete])
        XCTAssertEqual(commands.map(\.path), [
            "/v1/conversations",
            "/v1/conversations/\(conversationID.uuidString)",
            "/v1/conversations/\(conversationID.uuidString)"
        ])
    }

    func testListModelsEmitsResponseEvent() async throws {
        let policy = SessionPolicy(eventBufferLimit: 4)
        let transport = TestWebSocketTransport(policy: policy)
        let rest = TestRestConnection(policy: policy)
        let factory = TransportFactory(
            serverBackedRemote: { _ in transport },
            http: { _ in rest }
        )
        let descriptor = ProviderDescriptor(
            id: UUID(),
            kind: .serverBacked,
            storageKind: .remote,
            connectionType: .serverBacked
        )
        let capability = try ServerBackedLlmCapability(
            descriptor: descriptor,
            transportFactory: factory,
            policy: policy
        )

        let models = ["model-a", "model-b"]
        let identifier = UUID()
        let response = ServerBackedSessionEvent.message(
            .providerModelListResponse(
                ServerBackedProviderModelListResponseEvent(
                    requestID: identifier.uuidString,
                    models: models.map { .init(id: $0) }
                )
            )
        )
        await rest.setResponse(response, for: identifier)

        var iterator = capability.events().makeAsyncIterator()

        try await capability.listModels(LlmModelListRequest(requestID: identifier))

        _ = await iterator.next()
        let next = await iterator.next()
        if case let .providerModelListResponse(event)? = next {
            XCTAssertEqual(event.models.map(\.id), models)
        } else {
            XCTFail("Expected provider model list response")
        }
    }
}

// MARK: - Helpers

private actor TestWebSocketTransport: WebSocketConnection {
    nonisolated let policy: SessionPolicy

    private var commands: [TransportCommand] = []
    private var cancellations: [TransportCancellation] = []
    private let eventStream: AsyncStream<ServerBackedSessionEvent>
    private let eventContinuation: AsyncStream<ServerBackedSessionEvent>.Continuation
    private let provisioningStream: AsyncStream<ProvisionEvent>
    private let provisioningContinuation: AsyncStream<ProvisionEvent>.Continuation

    init(policy: SessionPolicy) {
        self.policy = policy
        let eventPair = AsyncStream.makeStream(
            of: ServerBackedSessionEvent.self,
            bufferingPolicy: .bufferingOldest(policy.eventBufferLimit)
        )
        eventStream = eventPair.stream
        eventContinuation = eventPair.continuation

        let provisioningPair = AsyncStream.makeStream(of: ProvisionEvent.self, bufferingPolicy: .unbounded)
        provisioningStream = provisioningPair.stream
        provisioningContinuation = provisioningPair.continuation
    }

    func send(_ command: TransportCommand) async throws {
        commands.append(command)
    }

    func events() -> AsyncStream<ServerBackedSessionEvent> {
        eventStream
    }

    func provisioningEvents() -> AsyncStream<ProvisionEvent> {
        provisioningStream
    }

    func cancel(id: TransportCancellation) {
        cancellations.append(id)
    }

    func yield(_ event: ServerBackedSessionEvent) {
        eventContinuation.yield(event)
    }

    func cancelled() -> [TransportCancellation] {
        cancellations
    }
}

private actor TestRestConnection: RestConnection {
    nonisolated let policy: SessionPolicy

    private var responses: [UUID: ServerBackedSessionEvent?] = [:]
    private var commands: [RestCommand] = []
    private let eventStream: AsyncStream<ServerBackedSessionEvent>
    private let eventContinuation: AsyncStream<ServerBackedSessionEvent>.Continuation
    private let provisioningStream: AsyncStream<ProvisionEvent>
    private let provisioningContinuation: AsyncStream<ProvisionEvent>.Continuation

    init(policy: SessionPolicy) {
        self.policy = policy
        let eventPair = AsyncStream.makeStream(
            of: ServerBackedSessionEvent.self,
            bufferingPolicy: .bufferingOldest(policy.eventBufferLimit)
        )
        eventStream = eventPair.stream
        eventContinuation = eventPair.continuation

        let provisioningPair = AsyncStream.makeStream(of: ProvisionEvent.self, bufferingPolicy: .unbounded)
        provisioningStream = provisioningPair.stream
        provisioningContinuation = provisioningPair.continuation
    }

    func send(_ command: TransportCommand) async throws {
        guard case let .rest(restCommand) = command.payload else { return }
        _ = try await execute(restCommand)
    }

    func events() -> AsyncStream<ServerBackedSessionEvent> {
        eventStream
    }

    func provisioningEvents() -> AsyncStream<ProvisionEvent> {
        provisioningStream
    }

    func cancel(id: TransportCancellation) {
        _ = id
        eventContinuation.finish()
        provisioningContinuation.finish()
    }

    func execute(_ command: RestCommand) async throws -> ServerBackedSessionEvent? {
        commands.append(command)
        return responses.removeValue(forKey: command.identifier)
    }

    func recordedCommands() -> [RestCommand] {
        commands
    }

    func setResponse(_ event: ServerBackedSessionEvent?, for identifier: UUID) {
        responses[identifier] = event
    }
}
