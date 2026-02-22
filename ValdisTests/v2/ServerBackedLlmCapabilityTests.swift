@testable import Valdis
import XCTest

final class ServerBackedLlmCapabilityTests: XCTestCase {
    func testCreateResponseReturnsCompletedResult() async throws {
        let policy = SessionPolicy(eventBufferLimit: 8)
        let transport = TestWebSocketTransport(policy: policy)
        let snapshot = makeServerBackedSnapshot(baseURL: "https://example.com")
        let capability = try ServerBackedLlmCapability(
            snapshot: snapshot,
            transport: transport,
            conversationsClient: .testValue,
            policy: policy,
            dateProvider: { Date(timeIntervalSince1970: 1) },
            uuidProvider: { UUID(uuidString: "00000000-0000-0000-0000-000000000001")! }
        )

        let conversationID = UUID(uuidString: "00000000-0000-0000-0000-000000000010")!
        let responseID = UUID(uuidString: "00000000-0000-0000-0000-000000000011")!
        let messageID = UUID(uuidString: "00000000-0000-0000-0000-000000000021")!
        let request = LlmInferenceRequest(
            conversationID: conversationID,
            responseID: responseID,
            requestID: responseID,
            replyToMessageID: messageID,
            items: [ConversationItemsCreateEvent.Item(text: "Hello", id: messageID)],
            modelID: "gpt-test"
        )

        async let result = capability.createResponse(request)
        try await Task.sleep(nanoseconds: 10_000_000)

        let messageEnvelope = try RealtimeEventEnvelope(
            ConversationItemAddedEvent(
                conversationID: request.conversationID,
                messageID: UUID(uuidString: "00000000-0000-0000-0000-000000000012")!,
                seq: 0,
                role: .assistant,
                text: "world",
                createdAt: Date(timeIntervalSince1970: 2),
                updatedAt: Date(timeIntervalSince1970: 2)
            )
        )
        await transport.yield(.message(messageEnvelope))

        let completionEnvelope = try RealtimeEventEnvelope(
            ConversationResponseCompletedEvent(
                conversationID: request.conversationID,
                responseID: request.responseID,
                updatedAt: Date(timeIntervalSince1970: 3)
            )
        )
        await transport.yield(.message(completionEnvelope))

        let outcome = try await result
        guard case let .completed(message, completion) = outcome else {
            XCTFail("Expected completed result, got \(outcome)")
            return
        }

        XCTAssertEqual(message.conversationID, conversationID)
        XCTAssertEqual(message.role, .assistant)
        XCTAssertEqual(message.text, "world")
        XCTAssertEqual(completion.conversationID, conversationID)
        XCTAssertEqual(completion.responseID, responseID)

        let commands = await transport.recordedCommands()
        XCTAssertEqual(commands.count, 1)

        guard case let .realtime(itemsEnvelope) = commands[0].payload else {
            XCTFail("Expected realtime payload")
            return
        }
        XCTAssertEqual(itemsEnvelope.type, .conversationItemsCreate)
        let itemsPayload = try XCTUnwrap(itemsEnvelope.decode(ConversationItemsCreateEvent.self))
        XCTAssertEqual(itemsPayload.conversation_id, request.conversationID)
        XCTAssertEqual(itemsPayload.items, request.items)
        XCTAssertEqual(itemsPayload.request_id, request.requestID)
        let responseEnvelope = try XCTUnwrap(itemsPayload.create_response)
        XCTAssertEqual(responseEnvelope.reply_to, request.replyToMessageID)
        XCTAssertEqual(responseEnvelope.response_id, request.responseID)
        XCTAssertEqual(responseEnvelope.model, request.modelID)
    }

    func testCreateResponseReturnsFailedResult() async throws {
        let policy = SessionPolicy(eventBufferLimit: 4)
        let transport = TestWebSocketTransport(policy: policy)
        let snapshot = makeServerBackedSnapshot()
        let capability = try ServerBackedLlmCapability(
            snapshot: snapshot,
            transport: transport,
            conversationsClient: .testValue,
            policy: policy
        )

        let request = LlmInferenceRequest(
            conversationID: UUID(),
            responseID: UUID(),
            requestID: UUID(),
            replyToMessageID: UUID(),
            items: [ConversationItemsCreateEvent.Item(text: "Hello", id: UUID())],
            modelID: "gpt-test"
        )

        async let result = capability.createResponse(request)
        try await Task.sleep(nanoseconds: 10_000_000)

        let failureEnvelope = try RealtimeEventEnvelope(
            ConversationResponseFailedEvent(
                conversationID: request.conversationID,
                responseID: request.responseID,
                error: RealtimeErrorPayload(message: "boom"),
                updatedAt: Date()
            )
        )
        await transport.yield(.message(failureEnvelope))

        let outcome = try await result
        guard case let .failed(payload) = outcome else {
            XCTFail("Expected failed result, got \(outcome)")
            return
        }
        XCTAssertEqual(payload.responseID, request.responseID)
        XCTAssertEqual(payload.error.message, "boom")
    }

    func testCreateResponseReturnsCancelledResult() async throws {
        let policy = SessionPolicy(eventBufferLimit: 4)
        let transport = TestWebSocketTransport(policy: policy)
        let snapshot = makeServerBackedSnapshot()
        let capability = try ServerBackedLlmCapability(
            snapshot: snapshot,
            transport: transport,
            conversationsClient: .testValue,
            policy: policy
        )

        let request = LlmInferenceRequest(
            conversationID: UUID(),
            responseID: UUID(),
            requestID: UUID(),
            replyToMessageID: UUID(),
            items: [ConversationItemsCreateEvent.Item(text: "Hello", id: UUID())],
            modelID: "gpt-test"
        )

        async let result = capability.createResponse(request)
        try await Task.sleep(nanoseconds: 10_000_000)

        let cancelledEnvelope = try RealtimeEventEnvelope(
            ConversationResponseCancelledEvent(
                conversationID: request.conversationID,
                responseID: request.responseID,
                updatedAt: Date()
            )
        )
        await transport.yield(.message(cancelledEnvelope))

        let outcome = try await result
        guard case let .cancelled(payload) = outcome else {
            XCTFail("Expected cancelled result, got \(outcome)")
            return
        }
        XCTAssertEqual(payload.responseID, request.responseID)
    }

    func testCancelResponseSendsTransportCancellation() async throws {
        let policy = SessionPolicy(eventBufferLimit: 4)
        let transport = TestWebSocketTransport(policy: policy)
        let snapshot = makeServerBackedSnapshot()
        let capability = try ServerBackedLlmCapability(
            snapshot: snapshot,
            transport: transport,
            conversationsClient: .testValue,
            policy: policy
        )

        let request = LlmInferenceRequest(
            conversationID: UUID(),
            responseID: UUID(),
            requestID: UUID(),
            replyToMessageID: UUID(),
            items: [ConversationItemsCreateEvent.Item(text: "Hello", id: UUID())],
            modelID: "gpt-test"
        )

        async let task = capability.createResponse(request)
        try await Task.sleep(nanoseconds: 10_000_000)

        try await capability.cancelResponse(
            LlmResponseCancellation(
                conversationID: request.conversationID,
                responseID: request.responseID
            )
        )

        let cancelled = await transport.cancelled()
        XCTAssertTrue(cancelled.contains(.command(request.requestID)))

        let cancelledEnvelope = try RealtimeEventEnvelope(
            ConversationResponseCancelledEvent(
                conversationID: request.conversationID,
                responseID: request.responseID,
                updatedAt: Date()
            )
        )
        await transport.yield(.message(cancelledEnvelope))
        _ = try await task
    }

    func testListModelsReturnsModels() async throws {
        let policy = SessionPolicy(eventBufferLimit: 4)
        let transport = TestWebSocketTransport(policy: policy)
        let snapshot = makeServerBackedSnapshot()
        let capability = try ServerBackedLlmCapability(
            snapshot: snapshot,
            transport: transport,
            conversationsClient: .testValue,
            policy: policy
        )

        let models = ["model-a", "model-b"]
        let identifier = UUID()
        let responseEnvelope = try RealtimeEventEnvelope(
            ProviderTagsResponseEvent(
                requestID: identifier.uuidString,
                models: models.map { .init(id: $0) }
            )
        )
        
        async let list = capability.listModels(LlmModelListRequest(requestID: identifier))
        try await Task.sleep(nanoseconds: 10_000_000)
        await transport.yield(.message(responseEnvelope))

        let result = try await list
        XCTAssertEqual(result.map(\.id), models)

        let commands = await transport.recordedCommands()
        XCTAssertEqual(commands.count, 1)
        guard case let .realtime(envelope) = commands[0].payload else {
            XCTFail("Expected realtime payload")
            return
        }
        XCTAssertEqual(envelope.type, .providerTagsRequest)
        let payload = try XCTUnwrap(envelope.decode(ProviderTagsRequestEvent.self))
        XCTAssertEqual(payload.request_id, identifier.uuidString)
    }

    func testListModelsCapturesWarning() async throws {
        let policy = SessionPolicy(eventBufferLimit: 4)
        let transport = TestWebSocketTransport(policy: policy)
        let snapshot = makeServerBackedSnapshot()
        let capability = try ServerBackedLlmCapability(
            snapshot: snapshot,
            transport: transport,
            conversationsClient: .testValue,
            policy: policy
        )

        let warning = "upstream provider offline"
        let identifier = UUID()
        let responseEnvelope = try RealtimeEventEnvelope(
            ProviderTagsResponseEvent(
                requestID: identifier.uuidString,
                models: [],
                error: warning
            )
        )

        async let list = capability.listModels(LlmModelListRequest(requestID: identifier))
        try await Task.sleep(nanoseconds: 10_000_000)
        await transport.yield(.message(responseEnvelope))

        _ = try await list
        let captured = await capability.modelListError(for: identifier)
        XCTAssertEqual(captured, warning)
        let cleared = await capability.modelListError(for: identifier)
        XCTAssertNil(cleared)
    }

    func testConversationsFacetUsesTransportCommands() async throws {
        let policy = SessionPolicy(eventBufferLimit: 4)
        let transport = TestWebSocketTransport(policy: policy)
        let snapshot = makeServerBackedSnapshot()
        let capability = try ServerBackedLlmCapability(
            snapshot: snapshot,
            transport: transport,
            conversationsClient: .testValue,
            policy: policy
        )

        let facet = try XCTUnwrap(capability.conversationsFacet as? ServerBackedConversationsFacet)

        let conversationID = UUID()
        try await facet.editConversation(id: conversationID, title: "B")
        try await facet.deleteConversation(id: conversationID)

        let commands = await transport.recordedCommands()
        XCTAssertEqual(commands.count, 2)

        guard case let .realtime(renameEnvelope) = commands[0].payload else {
            XCTFail("Expected rename command envelope")
            return
        }
        XCTAssertEqual(renameEnvelope.type, .conversationRenameRequest)
        let renamePayload = try XCTUnwrap(renameEnvelope.decode(ConversationRenameRequestEvent.self))
        XCTAssertEqual(renamePayload.conversation_id, conversationID)
        XCTAssertEqual(renamePayload.title, "B")

        guard case let .realtime(deleteEnvelope) = commands[1].payload else {
            XCTFail("Expected delete command envelope")
            return
        }
        XCTAssertEqual(deleteEnvelope.type, .conversationDeleteRequest)
        let deletePayload = try XCTUnwrap(deleteEnvelope.decode(ConversationDeleteRequestEvent.self))
        XCTAssertEqual(deletePayload.conversation_id, conversationID)
    }

}

// MARK: - Helpers

private func makeServerBackedSnapshot(
    baseURL: String = "",
    authKind: AuthKind = .none,
    keychainRef: String = "",
    credentials: String? = nil,
    params: ProviderInstanceParams = .default
) -> ProviderSnapshot {
    ProviderSnapshot(
        id: UUID(),
        capability: .llm,
        kind: .serverBacked,
        label: "Server-backed",
        baseURL: baseURL,
        authKind: authKind,
        keychainRef: keychainRef,
        credentials: credentials,
        params: params
    )
}

private final class TestWebSocketTransport: WebSocketConnection {
    let policy: SessionPolicy

    private let eventStream: AsyncStream<RealtimeSessionEvent>
    private let eventContinuation: AsyncStream<RealtimeSessionEvent>.Continuation
    private let provisioningStream: AsyncStream<ProvisionEvent>
    private let provisioningContinuation: AsyncStream<ProvisionEvent>.Continuation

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
            of: RealtimeSessionEvent.self,
            bufferingPolicy: .bufferingOldest(policy.eventBufferLimit)
        )
        self.eventStream = eventPair.stream
        self.eventContinuation = eventPair.continuation

        let provisioningPair = AsyncStream.makeStream(of: ProvisionEvent.self, bufferingPolicy: .unbounded)
        self.provisioningStream = provisioningPair.stream
        self.provisioningContinuation = provisioningPair.continuation
    }

    func send(_ command: TransportCommand) async throws {
        await state.appendCommand(command)
    }

    func events() -> AsyncStream<RealtimeSessionEvent> {
        eventStream
    }

    func provisioningEvents() -> AsyncStream<ProvisionEvent> {
        provisioningStream
    }

    func cancel(id: TransportCancellation) {
        Task { await state.appendCancellation(id) }
    }

    func shutdown() async {
        eventContinuation.finish()
        provisioningContinuation.finish()
    }

    func yield(_ event: RealtimeSessionEvent) async {
        eventContinuation.yield(event)
    }

    func cancelled() async -> [TransportCancellation] {
        await state.cancelled()
    }

    func recordedCommands() async -> [TransportCommand] {
        await state.recordedCommands()
    }
}
