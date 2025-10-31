@testable import Valdis
import XCTest

final class ServerBackedLlmCapabilityTests: XCTestCase {
    func testHappyPathStream() async throws {
        let policy = SessionPolicy(eventBufferLimit: 8)
        let transport = TestWebSocketTransport(policy: policy)
        let descriptor = ProviderDescriptor(
            id: UUID(),
            kind: .serverBacked,
            baseURL: "https://example.com",
        )
        let capability = try ServerBackedLlmCapability(
            descriptor: descriptor,
            transport: transport,
            policy: policy,
            dateProvider: { Date(timeIntervalSince1970: 0) },
            uuidProvider: { UUID(uuidString: "00000000-0000-0000-0000-000000000001")! }
        )

        var iterator = capability.events().makeAsyncIterator()

        let conversationID = UUID(uuidString: "00000000-0000-0000-0000-000000000010")!
        let responseID = UUID(uuidString: "00000000-0000-0000-0000-000000000011")!
        let request = LlmInferenceRequest(
            conversationID: conversationID,
            responseID: responseID,
            items: [ConversationItemsCreateEvent.Item(text: "Hello", id: responseID)],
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

        if case let .conversationItemAdded(message)? = third {
            XCTAssertEqual(message.text, "world")
        } else {
            XCTFail("Expected messageCreated event")
        }

        if case let .responseCompleted(completed)? = fourth {
            XCTAssertEqual(completed.responseID, request.responseID)
        } else {
            XCTFail("Expected responseCompleted event")
        }

        let recordedCommands = await transport.recordedCommands()
        XCTAssertEqual(recordedCommands.count, 1)
        let createCommand = recordedCommands[0]
        XCTAssertEqual(createCommand.id, UUID(uuidString: "00000000-0000-0000-0000-000000000001"))
        guard case let .envelope(event) = createCommand.payload else {
            XCTFail("Expected envelope payload")
            return
        }
        guard case let .command(envelope) = event else {
            XCTFail("Expected command event payload")
            return
        }
        XCTAssertEqual(envelope.type, .conversationItemsCreate)
        let payload = try XCTUnwrap(envelope.decode(ConversationItemsCreateEvent.self))
        XCTAssertEqual(payload.conversation_id, request.conversationID)
        XCTAssertEqual(payload.items, request.items)
        XCTAssertEqual(payload.model, request.modelID)
    }

    func testTransportErrorFinishesStream() async throws {
        let policy = SessionPolicy(eventBufferLimit: 4)
        let transport = TestWebSocketTransport(policy: policy)
        let descriptor = ProviderDescriptor(
            id: UUID(),
            kind: .serverBacked,
        )
        let capability = try ServerBackedLlmCapability(
            descriptor: descriptor,
            transport: transport,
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

    func testCancelResponseSendsCommandAndCancelsTransport() async throws {
        let policy = SessionPolicy(eventBufferLimit: 4)
        let transport = TestWebSocketTransport(policy: policy)
        let descriptor = ProviderDescriptor(
            id: UUID(),
            kind: .serverBacked,
        )
        let capability = try ServerBackedLlmCapability(
            descriptor: descriptor,
            transport: transport,
            policy: policy
        )

        _ = capability.events()

        let conversationID = UUID()
        let responseID = UUID()
        let request = LlmInferenceRequest(
            conversationID: conversationID,
            responseID: responseID,
            items: [ConversationItemsCreateEvent.Item(text: "Hello", id: responseID)],
            prompt: "Hello",
            modelID: "gpt"
        )
        try await capability.createResponse(request)

        let cancellation = LlmResponseCancellation(
            conversationID: request.conversationID,
            responseID: request.responseID
        )
        try await capability.cancelResponse(cancellation)

        let recorded = await transport.recordedCommands()
        XCTAssertEqual(recorded.count, 1)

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
        let descriptor = ProviderDescriptor(
            id: UUID(),
            kind: .serverBacked,
        )
        let capability = try ServerBackedLlmCapability(
            descriptor: descriptor,
            transport: transport,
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

    func testConversationsFacetUsesTransportCommands() async throws {
        let policy = SessionPolicy(eventBufferLimit: 4)
        let transport = TestWebSocketTransport(policy: policy)
        let descriptor = ProviderDescriptor(
            id: UUID(),
            kind: .serverBacked,
        )
        let capability = try ServerBackedLlmCapability(
            descriptor: descriptor,
            transport: transport,
            policy: policy
        )

        let facet = try XCTUnwrap(capability.conversationsFacet as? ServerBackedConversationsFacet)

        let conversationID = UUID()
        try await facet.createConversation(id: conversationID, title: "A")
        try await facet.editConversation(id: conversationID, title: "B")
        try await facet.deleteConversation(id: conversationID)

        let commands = await transport.recordedCommands()
        XCTAssertEqual(commands.count, 3)

        guard case let .envelope(createEvent) = commands[0].payload,
              case let .command(createEnvelope) = createEvent else {
            XCTFail("Expected create command envelope")
            return
        }
        XCTAssertEqual(createEnvelope.type, .conversationCreate)
        let createPayload = try XCTUnwrap(createEnvelope.decode(ConversationCreateEvent.self))
        XCTAssertEqual(createPayload.conversation_id, conversationID)

        guard case let .envelope(renameEvent) = commands[1].payload,
              case let .command(renameEnvelope) = renameEvent else {
            XCTFail("Expected rename command envelope")
            return
        }
        XCTAssertEqual(renameEnvelope.type, .conversationRenameRequest)
        let renamePayload = try XCTUnwrap(renameEnvelope.decode(ConversationRenameRequestEvent.self))
        XCTAssertEqual(renamePayload.conversation_id, conversationID)
        XCTAssertEqual(renamePayload.title, "B")

        guard case let .envelope(deleteEvent) = commands[2].payload,
              case let .command(deleteEnvelope) = deleteEvent else {
            XCTFail("Expected delete command envelope")
            return
        }
        XCTAssertEqual(deleteEnvelope.type, .conversationDeleteRequest)
        let deletePayload = try XCTUnwrap(deleteEnvelope.decode(ConversationDeleteRequestEvent.self))
        XCTAssertEqual(deletePayload.conversation_id, conversationID)
    }

    func testListModelsEmitsResponseEvent() async throws {
        let policy = SessionPolicy(eventBufferLimit: 4)
        let transport = TestWebSocketTransport(policy: policy)
        let descriptor = ProviderDescriptor(
            id: UUID(),
            kind: .serverBacked,
        )
        let capability = try ServerBackedLlmCapability(
            descriptor: descriptor,
            transport: transport,
            policy: policy
        )

        let models = ["model-a", "model-b"]
        let identifier = UUID()
        let response = ServerBackedSessionEvent.message(
            .providerTagsResponse(
                ServerBackedProviderTagsResponseEvent(
                    requestID: identifier.uuidString,
                    models: models.map { .init(id: $0) }
                )
            )
        )

        var iterator = capability.events().makeAsyncIterator()

        try await capability.listModels(LlmModelListRequest(requestID: identifier))

        await transport.yield(response)

        let commands = await transport.recordedCommands()
        XCTAssertEqual(commands.count, 1)
        guard case let .envelope(event) = commands[0].payload,
              case let .command(envelope) = event else {
            XCTFail("Expected model list command envelope")
            return
        }
        XCTAssertEqual(envelope.type, .providerTagsRequest)
        let payload = try XCTUnwrap(envelope.decode(ProviderTagsRequestEvent.self))
        XCTAssertEqual(payload.request_id, identifier.uuidString)

        _ = await iterator.next()
        let next = await iterator.next()
        if case let .providerTagsResponse(event)? = next {
            XCTAssertEqual(event.models.map(\.id), models)
        } else {
            XCTFail("Expected provider model list response")
        }
    }
}

// MARK: - Helpers

private final class TestWebSocketTransport: WebSocketConnection {
    let policy: SessionPolicy

    // Иммутабельные: безопасно отдавать из sync-методов
    private let eventStream: AsyncStream<ServerBackedSessionEvent>
    private let eventContinuation: AsyncStream<ServerBackedSessionEvent>.Continuation
    private let provisioningStream: AsyncStream<ProvisionEvent>
    private let provisioningContinuation: AsyncStream<ProvisionEvent>.Continuation

    // Вся мутируемая часть — за актором
    private actor State {
        var commands: [TransportCommand] = []
        var cancellations: [TransportCancellation] = []

        func appendCommand(_ command: TransportCommand) { commands.append(command) }
        func appendCancellation(_ id: TransportCancellation) { cancellations.append(id) }
        func recordedCommands() -> [TransportCommand] { commands }
        func cancelled() -> [TransportCancellation] { cancellations }
    }
    private let state = State()

    init(policy: SessionPolicy) {
        self.policy = policy

        let eventPair = AsyncStream.makeStream(
            of: ServerBackedSessionEvent.self,
            bufferingPolicy: .bufferingOldest(policy.eventBufferLimit)
        )
        self.eventStream = eventPair.stream
        self.eventContinuation = eventPair.continuation

        let provisioningPair = AsyncStream.makeStream(of: ProvisionEvent.self, bufferingPolicy: .unbounded)
        self.provisioningStream = provisioningPair.stream
        self.provisioningContinuation = provisioningPair.continuation
    }

    // MARK: - WebSocketConnection

    func send(_ command: TransportCommand) async throws {
        await state.appendCommand(command)
    }

    func events() -> AsyncStream<ServerBackedSessionEvent> {
        eventStream
    }

    func provisioningEvents() -> AsyncStream<ProvisionEvent> {
        provisioningStream
    }

    func cancel(id: TransportCancellation) {
        // протокол sync — фиксируем отмену асинхронно
        Task { await state.appendCancellation(id) }
    }

    // MARK: - Test helpers

    func yield(_ event: ServerBackedSessionEvent) async {
        eventContinuation.yield(event)
    }

    func cancelled() async -> [TransportCancellation] {
        await state.cancelled()
    }

    func recordedCommands() async -> [TransportCommand] {
        await state.recordedCommands()
    }
}
