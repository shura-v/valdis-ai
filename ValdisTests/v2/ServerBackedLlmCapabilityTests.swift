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
            modelID: "gpt-test"
        )

        let eventsTask = Task {
            try await capability.createResponseEvents(request)
        }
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

        let collected = await LlmResponseResult.collect(from: try await eventsTask.value)
        let outcome = try XCTUnwrap(collected)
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

        guard case let .realtime(responseEnvelope) = commands[0].payload else {
            XCTFail("Expected realtime payload")
            return
        }
        XCTAssertEqual(responseEnvelope.type, .conversationResponseCreate)
        let payload = try XCTUnwrap(responseEnvelope.decode(ConversationResponseCreateEvent.self))
        XCTAssertEqual(payload.conversation_id, request.conversationID)
        XCTAssertEqual(payload.request_id, request.requestID)
        XCTAssertEqual(payload.reply_to, request.replyToMessageID)
        XCTAssertEqual(payload.response_id, request.responseID)
        XCTAssertEqual(payload.model, request.modelID)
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
            modelID: "gpt-test"
        )

        let eventsTask = Task {
            try await capability.createResponseEvents(request)
        }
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

        let collected = await LlmResponseResult.collect(from: try await eventsTask.value)
        let outcome = try XCTUnwrap(collected)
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
            modelID: "gpt-test"
        )

        let eventsTask = Task {
            try await capability.createResponseEvents(request)
        }
        try await Task.sleep(nanoseconds: 10_000_000)

        let cancelledEnvelope = try RealtimeEventEnvelope(
            ConversationResponseCancelledEvent(
                conversationID: request.conversationID,
                responseID: request.responseID,
                updatedAt: Date()
            )
        )
        await transport.yield(.message(cancelledEnvelope))

        let collected = await LlmResponseResult.collect(from: try await eventsTask.value)
        let outcome = try XCTUnwrap(collected)
        guard case let .cancelled(payload) = outcome else {
            XCTFail("Expected cancelled result, got \(outcome)")
            return
        }
        XCTAssertEqual(payload.responseID, request.responseID)
    }

    func testTopLevelRealtimeErrorPreservesRemoteAppErrorMetadata() async throws {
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
            modelID: "gpt-test"
        )

        let eventsTask = Task {
            try await capability.createResponseEvents(request)
        }
        try await Task.sleep(nanoseconds: 10_000_000)

        let errorEnvelope = try RealtimeEventEnvelope(
            ErrorEvent(
                error: RealtimeErrorPayload(
                    request_id: request.requestID.uuidString,
                    message: "This runtime is unavailable.",
                    details: [
                        "app_error_code": AppErrorCode.provider(.capabilityUnavailable).stableCode,
                        "provider_error": "capability_unavailable",
                        "provider_reason": "Missing API key"
                    ]
                )
            )
        )
        await transport.yield(.message(errorEnvelope))

        let collected = await LlmResponseResult.collect(from: try await eventsTask.value)
        let outcome = try XCTUnwrap(collected)
        guard case let .failed(payload) = outcome else {
            XCTFail("Expected failed result, got \(outcome)")
            return
        }
        XCTAssertEqual(
            AppError.from(realtimePayload: payload.error).code,
            AppErrorCode.provider(.capabilityUnavailable)
        )
        XCTAssertEqual(payload.error.details["provider_error"], "capability_unavailable")
        XCTAssertEqual(payload.error.details["provider_reason"], "Missing API key")
    }

    func testTopLevelRealtimeErrorFailsOnlyMatchingResponseRequest() async throws {
        let policy = SessionPolicy(eventBufferLimit: 8)
        let transport = TestWebSocketTransport(policy: policy)
        let snapshot = makeServerBackedSnapshot()
        let capability = try ServerBackedLlmCapability(
            snapshot: snapshot,
            transport: transport,
            conversationsClient: .testValue,
            policy: policy
        )

        let firstRequest = LlmInferenceRequest(
            conversationID: UUID(),
            responseID: UUID(),
            requestID: UUID(),
            replyToMessageID: UUID(),
            modelID: "gpt-test"
        )
        let secondRequest = LlmInferenceRequest(
            conversationID: UUID(),
            responseID: UUID(),
            requestID: UUID(),
            replyToMessageID: UUID(),
            modelID: "gpt-test"
        )

        let firstEventsTask = Task {
            try await capability.createResponseEvents(firstRequest)
        }
        let secondEventsTask = Task {
            try await capability.createResponseEvents(secondRequest)
        }
        try await Task.sleep(nanoseconds: 10_000_000)

        let failureEnvelope = try RealtimeEventEnvelope(
            ErrorEvent(
                error: RealtimeErrorPayload(
                    request_id: firstRequest.requestID.uuidString,
                    message: "Missing API key",
                    details: [
                        "app_error_code": AppErrorCode.provider(.capabilityUnavailable).stableCode
                    ]
                )
            )
        )
        await transport.yield(.message(failureEnvelope))

        let completionEnvelope = try RealtimeEventEnvelope(
            ConversationResponseCompletedEvent(
                conversationID: secondRequest.conversationID,
                responseID: secondRequest.responseID,
                updatedAt: Date()
            )
        )
        let messageEnvelope = try RealtimeEventEnvelope(
            ConversationItemAddedEvent(
                conversationID: secondRequest.conversationID,
                messageID: UUID(),
                seq: 0,
                role: .assistant,
                text: "done",
                createdAt: Date(),
                updatedAt: Date()
            )
        )
        await transport.yield(.message(messageEnvelope))
        await transport.yield(.message(completionEnvelope))

        let firstEvents = try await firstEventsTask.value
        let secondEvents = try await secondEventsTask.value
        let firstCollected = await LlmResponseResult.collect(from: firstEvents)
        let secondCollected = await LlmResponseResult.collect(from: secondEvents)
        let firstOutcome = try XCTUnwrap(firstCollected)
        let secondOutcome = try XCTUnwrap(secondCollected)

        guard case let .failed(firstPayload) = firstOutcome else {
            XCTFail("Expected first response to fail, got \(firstOutcome)")
            return
        }
        XCTAssertEqual(firstPayload.responseID, firstRequest.responseID)
        XCTAssertEqual(
            AppError.from(realtimePayload: firstPayload.error).code,
            AppErrorCode.provider(.capabilityUnavailable)
        )

        guard case let .completed(message, completion) = secondOutcome else {
            XCTFail("Expected second response to complete, got \(secondOutcome)")
            return
        }
        XCTAssertEqual(message.conversationID, secondRequest.conversationID)
        XCTAssertEqual(completion.responseID, secondRequest.responseID)
    }

    func testUnscopedTopLevelRealtimeErrorFailsAllPendingRequests() async throws {
        let policy = SessionPolicy(eventBufferLimit: 8)
        let transport = TestWebSocketTransport(policy: policy)
        let snapshot = makeServerBackedSnapshot()
        let capability = try ServerBackedLlmCapability(
            snapshot: snapshot,
            transport: transport,
            conversationsClient: .testValue,
            policy: policy
        )

        let responseRequest = LlmInferenceRequest(
            conversationID: UUID(),
            responseID: UUID(),
            requestID: UUID(),
            replyToMessageID: UUID(),
            modelID: "gpt-test"
        )
        let modelRequest = LlmModelListRequest(requestID: UUID())

        let responseEventsTask = Task {
            try await capability.createResponseEvents(responseRequest)
        }
        let modelsTask = Task<[LlmModel], Error> {
            try await capability.listModels(modelRequest)
        }
        try await Task.sleep(nanoseconds: 10_000_000)

        let envelope = try RealtimeEventEnvelope(
            ErrorEvent(
                error: RealtimeErrorPayload(
                    message: "Route failed before request correlation",
                    details: [
                        "app_error_code": AppErrorCode.realtime(.invalidPayload).stableCode
                    ]
                )
            )
        )
        await transport.yield(.message(envelope))

        let responseEvents = try await responseEventsTask.value
        let collectedResponse = await LlmResponseResult.collect(from: responseEvents)
        let responseOutcome = try XCTUnwrap(collectedResponse)
        guard case let .failed(responseFailure) = responseOutcome else {
            XCTFail("Expected response stream to fail, got \(responseOutcome)")
            return
        }
        XCTAssertEqual(
            AppError.from(realtimePayload: responseFailure.error).code,
            AppErrorCode.realtime(.invalidPayload)
        )

        await XCTAssertThrowsErrorAsync(try await modelsTask.value) { error in
            let appError = error as? AppError
            XCTAssertEqual(appError?.code, .realtime(.invalidPayload))
        }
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
            modelID: "gpt-test"
        )

        let eventsTask = Task {
            try await capability.createResponseEvents(request)
        }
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
        _ = await LlmResponseResult.collect(from: try await eventsTask.value)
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

    func testListModelsFailsWhenResponseContainsErrorPayload() async throws {
        let policy = SessionPolicy(eventBufferLimit: 4)
        let transport = TestWebSocketTransport(policy: policy)
        let snapshot = makeServerBackedSnapshot()
        let capability = try ServerBackedLlmCapability(
            snapshot: snapshot,
            transport: transport,
            conversationsClient: .testValue,
            policy: policy
        )

        let appError = AppError(code: .provider(.operationFailed))
        let identifier = UUID()
        let responseEnvelope = try RealtimeEventEnvelope(
            ProviderTagsResponseEvent(
                requestID: identifier.uuidString,
                models: [],
                error: appError.realtimePayload(requestID: identifier.uuidString)
            )
        )

        let listTask = Task<[LlmModel], Error> {
            try await capability.listModels(LlmModelListRequest(requestID: identifier))
        }
        try await Task.sleep(nanoseconds: 10_000_000)
        await transport.yield(.message(responseEnvelope))

        await XCTAssertThrowsErrorAsync(try await listTask.value) { error in
            let appError = error as? AppError
            XCTAssertEqual(appError?.code, .provider(.operationFailed))
        }
    }

    func testListModelsCancellationMapsToCancelledAppError() async throws {
        let policy = SessionPolicy(eventBufferLimit: 4)
        let sendGate = AsyncGate()
        let transport = TestWebSocketTransport(
            policy: policy,
            beforeSend: { _ in
                await sendGate.markReached()
                await sendGate.wait()
            }
        )
        let snapshot = makeServerBackedSnapshot()
        let capability = try ServerBackedLlmCapability(
            snapshot: snapshot,
            transport: transport,
            conversationsClient: .testValue,
            policy: policy
        )

        let identifier = UUID()
        let task = Task {
            try await capability.listModels(LlmModelListRequest(requestID: identifier))
        }

        await sendGate.waitUntilReached()
        task.cancel()
        await sendGate.release()

        do {
            _ = try await task.value
            XCTFail("Expected cancellation")
        } catch {
            let appError = AppError.from(error)
            XCTAssertEqual(appError.code, .inference(.cancelled))
        }
    }

    func testListModelsImmediateCancellationDoesNotHangWithoutTimeout() async throws {
        let policy = SessionPolicy(eventBufferLimit: 4, requestTimeout: .zero)
        let transport = TestWebSocketTransport(policy: policy)
        let snapshot = makeServerBackedSnapshot()
        let capability = try ServerBackedLlmCapability(
            snapshot: snapshot,
            transport: transport,
            conversationsClient: .testValue,
            policy: policy
        )

        let identifier = UUID()
        let task = Task {
            try await capability.listModels(LlmModelListRequest(requestID: identifier))
        }
        task.cancel()

        enum Timeout: Error { case elapsed }

        do {
            _ = try await withThrowingTaskGroup(of: [LlmModel].self) { group in
                group.addTask {
                    try await task.value
                }
                group.addTask {
                    try await Task.sleep(for: .milliseconds(200))
                    throw Timeout.elapsed
                }

                let result = try await group.next()
                group.cancelAll()
                return try XCTUnwrap(result)
            }
            XCTFail("Expected cancellation")
        } catch is Timeout {
            XCTFail("Immediate cancellation should not hang")
        } catch {
            let appError = AppError.from(error)
            XCTAssertEqual(appError.code, .inference(.cancelled))
        }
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

private actor AsyncGate {
    private var reached = false
    private var released = false
    private var reachedWaiters: [CheckedContinuation<Void, Never>] = []
    private var releaseWaiters: [CheckedContinuation<Void, Never>] = []

    func markReached() {
        reached = true
        let waiters = reachedWaiters
        reachedWaiters.removeAll()
        for waiter in waiters {
            waiter.resume()
        }
    }

    func waitUntilReached() async {
        guard reached == false else { return }
        await withCheckedContinuation { continuation in
            reachedWaiters.append(continuation)
        }
    }

    func wait() async {
        guard released == false else { return }
        await withCheckedContinuation { continuation in
            releaseWaiters.append(continuation)
        }
    }

    func release() {
        released = true
        let waiters = releaseWaiters
        releaseWaiters.removeAll()
        for waiter in waiters {
            waiter.resume()
        }
    }
}

private final class TestWebSocketTransport: WebSocketConnection {
    let policy: SessionPolicy

    private let eventStream: AsyncStream<RealtimeSessionEvent>
    private let eventContinuation: AsyncStream<RealtimeSessionEvent>.Continuation
    private let provisioningStream: AsyncStream<ProvisionEvent>
    private let provisioningContinuation: AsyncStream<ProvisionEvent>.Continuation
    private let beforeSend: (@Sendable (TransportCommand) async -> Void)?

    private actor State {
        var commands: [TransportCommand] = []
        var cancellations: [TransportCancellation] = []

        func appendCommand(_ command: TransportCommand) { commands.append(command) }
        func appendCancellation(_ id: TransportCancellation) { cancellations.append(id) }
        func recordedCommands() -> [TransportCommand] { commands }
        func cancelled() -> [TransportCancellation] { cancellations }
    }
    private let state = State()

    init(
        policy: SessionPolicy,
        beforeSend: (@Sendable (TransportCommand) async -> Void)? = nil
    ) {
        self.policy = policy
        self.beforeSend = beforeSend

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
        if let beforeSend {
            await beforeSend(command)
        }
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
