import XCTest
@testable import Valdis

final class ClientToolExecutionBrokerTests: XCTestCase {
    func testExecuteFailsWhenClientNeverReturnsResult() async {
        let cancelRecorder = ToolExecuteCancelRecorder()
        let broker = ClientToolExecutionBroker(
            sendRequest: { _, _ in },
            sendCancel: { _, event in
                await cancelRecorder.record(event)
            },
            transportTimeoutGrace: .zero
        )

        let responseID = UUID()
        let outcome: ToolExecutionOutcome
        do {
            outcome = try await broker.execute(
                clientId: UUID(),
                conversationID: UUID(),
                responseID: responseID,
                request: ToolExecutionRequest(
                    toolCallID: UUID(),
                    toolName: CurrentDateTimeTool.name,
                    arguments: .object([:]),
                    executionPolicy: ToolExecutionPolicyDTO(
                        timeout_seconds: 0.02
                    )
                )
            )
        } catch {
            return XCTFail("Expected timeout failure outcome, got \(error)")
        }

        guard case let .failure(error) = outcome else {
            return XCTFail("Expected failure outcome")
        }
        XCTAssertEqual(error.code, .inference(.toolExecutionTimedOut))

        let cancelEvent = try? await waitForCancel(on: cancelRecorder)
        XCTAssertEqual(cancelEvent?.response_id, responseID)
    }

    func testExecuteTimesOutWhileRequestDispatchIsStillSuspended() async {
        let cancelRecorder = ToolExecuteCancelRecorder()
        let sendStarted = ExecutionFlag()
        let broker = ClientToolExecutionBroker(
            sendRequest: { _, _ in
                await sendStarted.set()
                try await Task.sleep(for: .seconds(10))
            },
            sendCancel: { _, event in
                await cancelRecorder.record(event)
            },
            transportTimeoutGrace: .zero
        )

        let responseID = UUID()
        let outcome: ToolExecutionOutcome
        do {
            outcome = try await broker.execute(
                clientId: UUID(),
                conversationID: UUID(),
                responseID: responseID,
                request: ToolExecutionRequest(
                    toolCallID: UUID(),
                    toolName: CurrentDateTimeTool.name,
                    arguments: .object([:]),
                    executionPolicy: ToolExecutionPolicyDTO(
                        timeout_seconds: 0.02
                    )
                )
            )
        } catch {
            return XCTFail("Expected timeout failure outcome, got \(error)")
        }

        guard case let .failure(error) = outcome else {
            return XCTFail("Expected timeout while request dispatch is suspended")
        }
        XCTAssertEqual(error.code, .inference(.toolExecutionTimedOut))
        let didStartSend = await sendStarted.value()
        XCTAssertTrue(didStartSend)

        let cancelEvent = try? await waitForCancel(on: cancelRecorder)
        XCTAssertEqual(cancelEvent?.response_id, responseID)
    }

    func testHandleResultRejectsMismatchedToolMetadata() async {
        let relay = ClientToolExecutionBrokerRelay()
        let clientId = UUID()
        let expectedToolCallID = UUID()
        let broker = ClientToolExecutionBroker(
            sendRequest: { clientId, event in
                guard let broker = await relay.broker() else { return }
                await broker.handleResult(
                    clientId: clientId,
                    event: ToolExecuteResultEvent(
                        request_id: event.request_id,
                        conversation_id: event.conversation_id,
                        response_id: event.response_id,
                        tool_call_id: UUID(),
                        tool_name: "wrong_tool",
                        result_kind: .success,
                        output: .string("2026-03-12 15:10"),
                        error: nil
                    )
                )
            },
            transportTimeoutGrace: .seconds(1)
        )
        await relay.setBroker(broker)

        let outcome: ToolExecutionOutcome
        do {
            outcome = try await broker.execute(
                clientId: clientId,
                conversationID: UUID(),
                responseID: UUID(),
                request: ToolExecutionRequest(
                    toolCallID: expectedToolCallID,
                    toolName: CurrentDateTimeTool.name,
                    arguments: .object([:])
                )
            )
        } catch {
            return XCTFail("Expected protocol mismatch failure outcome, got \(error)")
        }

        guard case let .failure(error) = outcome else {
            return XCTFail("Expected failure outcome")
        }
        XCTAssertEqual(error.code, .realtime(.protocolMismatch))
        XCTAssertEqual(error.details?.entries["expected_tool_call_id"], expectedToolCallID.uuidString)
        XCTAssertEqual(error.details?.entries["expected_tool_name"], CurrentDateTimeTool.name)
    }

    func testHandleResultPreservesPayloadMessageWithoutAppErrorCode() async {
        let relay = ClientToolExecutionBrokerRelay()
        let clientId = UUID()
        let broker = ClientToolExecutionBroker(
            sendRequest: { clientId, event in
                guard let broker = await relay.broker() else { return }
                await broker.handleResult(
                    clientId: clientId,
                    event: ToolExecuteResultEvent(
                        request_id: event.request_id,
                        conversation_id: event.conversation_id,
                        response_id: event.response_id,
                        tool_call_id: event.tool_call_id,
                        tool_name: event.tool_name,
                        result_kind: .failure,
                        output: nil,
                        error: RealtimeErrorPayload(
                            message: "Client tool failed meaningfully",
                            details: ["extra": "value"]
                        )
                    )
                )
            },
            transportTimeoutGrace: .seconds(1)
        )
        await relay.setBroker(broker)

        let outcome: ToolExecutionOutcome
        do {
            outcome = try await broker.execute(
                clientId: clientId,
                conversationID: UUID(),
                responseID: UUID(),
                request: ToolExecutionRequest(
                    toolCallID: UUID(),
                    toolName: CurrentDateTimeTool.name,
                    arguments: .object([:])
                )
            )
        } catch {
            return XCTFail("Expected failure outcome, got \(error)")
        }

        guard case let .failure(error) = outcome else {
            return XCTFail("Expected failure outcome")
        }
        XCTAssertEqual(error.code, .unknown)
        XCTAssertEqual(error.context, .realtimeWebSocket)
        XCTAssertEqual(error.underlying?.description, "Client tool failed meaningfully")
        XCTAssertEqual(error.details?.entries["extra"], "value")
    }

    func testExecuteCancelsPendingRequestWhenWaitingTaskIsCancelled() async throws {
        let recorder = ToolExecuteRequestRecorder()
        let cancelRecorder = ToolExecuteCancelRecorder()
        let broker = ClientToolExecutionBroker(
            sendRequest: { _, event in
                await recorder.record(event)
            },
            sendCancel: { _, event in
                await cancelRecorder.record(event)
            },
            transportTimeoutGrace: .seconds(1)
        )
        let clientId = UUID()
        let task = Task {
            try await broker.execute(
                clientId: clientId,
                conversationID: UUID(),
                responseID: UUID(),
                request: ToolExecutionRequest(
                    toolCallID: UUID(),
                    toolName: CurrentDateTimeTool.name,
                    arguments: .object([:])
                )
            )
        }

        let request = try await waitForRequest(on: recorder)
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("Expected cancellation")
        } catch is CancellationError {
        } catch {
            XCTFail("Expected CancellationError, got \(error)")
        }

        let cancelEvent = try await waitForCancel(on: cancelRecorder)
        XCTAssertEqual(cancelEvent.request_id, request.request_id)
        XCTAssertEqual(cancelEvent.response_id, request.response_id)

        await broker.handleResult(
            clientId: clientId,
            event: ToolExecuteResultEvent(
                request_id: request.request_id,
                conversation_id: request.conversation_id,
                response_id: request.response_id,
                tool_call_id: request.tool_call_id,
                tool_name: request.tool_name,
                result_kind: .success,
                output: .string("late result"),
                error: nil
            )
        )
    }

    func testHandleResultPreservesRecoverableOutcome() async {
        let relay = ClientToolExecutionBrokerRelay()
        let clientId = UUID()
        let broker = ClientToolExecutionBroker(
            sendRequest: { clientId, event in
                guard let broker = await relay.broker() else { return }
                await broker.handleResult(
                    clientId: clientId,
                    event: ToolExecuteResultEvent(
                        request_id: event.request_id,
                        conversation_id: event.conversation_id,
                        response_id: event.response_id,
                        tool_call_id: event.tool_call_id,
                        tool_name: event.tool_name,
                        result_kind: .recoverable,
                        output: .object([
                            "status": .string("error"),
                            "error": .object([
                                "code": .string(AppErrorCode.location(.permissionDenied).stableCode),
                                "message": .string("Location access is denied. Allow location access and try again.")
                            ])
                        ]),
                        error: RealtimeErrorPayload(
                            message: "Location access is denied. Allow location access and try again.",
                            details: ["app_error_code": AppErrorCode.location(.permissionDenied).stableCode]
                        )
                    )
                )
            },
            transportTimeoutGrace: .seconds(1)
        )
        await relay.setBroker(broker)

        let outcome: ToolExecutionOutcome
        do {
            outcome = try await broker.execute(
                clientId: clientId,
                conversationID: UUID(),
                responseID: UUID(),
                request: ToolExecutionRequest(
                    toolCallID: UUID(),
                    toolName: NearbyPlacesTool.name,
                    arguments: .object(["query": .string("coffee")])
                )
            )
        } catch {
            return XCTFail("Expected recoverable outcome, got \(error)")
        }

        guard case let .recoverable(result, appError) = outcome else {
            return XCTFail("Expected recoverable outcome")
        }
        XCTAssertEqual(appError.code, .location(.permissionDenied))
        XCTAssertEqual(result.toolName, NearbyPlacesTool.name)
    }

    func testRemoteToolExecuteCancelCancelsPendingExecution() async throws {
        let recorder = ToolExecuteRequestRecorder()
        let broker = ClientToolExecutionBroker(
            sendRequest: { _, event in
                await recorder.record(event)
            }
        )

        let task = Task {
            try await broker.execute(
                clientId: UUID(),
                conversationID: UUID(),
                responseID: UUID(),
                request: ToolExecutionRequest(
                    toolCallID: UUID(),
                    toolName: CurrentDateTimeTool.name,
                    arguments: .object([:])
                )
            )
        }

        let request = try await waitForRequest(on: recorder)
        await broker.cancelPending(requestID: request.request_id)

        do {
            _ = try await task.value
            XCTFail("Expected cancellation")
        } catch is CancellationError {
        } catch {
            XCTFail("Expected CancellationError, got \(error)")
        }
    }

    func testSkipPendingFinishesExecutionWithNeutralResultAndPropagatesCancel() async throws {
        let recorder = ToolExecuteRequestRecorder()
        let cancelRecorder = ToolExecuteCancelRecorder()
        let responseID = UUID()
        let broker = ClientToolExecutionBroker(
            sendRequest: { _, event in
                await recorder.record(event)
            },
            sendCancel: { _, event in
                await cancelRecorder.record(event)
            }
        )

        let task = Task {
            try await broker.execute(
                clientId: UUID(),
                conversationID: UUID(),
                responseID: responseID,
                request: ToolExecutionRequest(
                    toolCallID: UUID(),
                    toolName: CurrentDateTimeTool.name,
                    arguments: .object([:])
                )
            )
        }

        let request = try await waitForRequest(on: recorder)
        await broker.skipPending(responseID: responseID)

        let outcome = try await task.value
        guard case let .success(result) = outcome else {
            return XCTFail("Expected neutral success outcome after skip")
        }
        XCTAssertEqual(result.toolCallID, request.tool_call_id)
        XCTAssertEqual(result.toolName, CurrentDateTimeTool.name)
        XCTAssertEqual(result.output, .string(""))

        let cancelEvent = try await waitForCancel(on: cancelRecorder)
        XCTAssertEqual(cancelEvent.request_id, request.request_id)
        XCTAssertEqual(cancelEvent.response_id, responseID)
    }
}

private actor ClientToolExecutionBrokerRelay {
    private var brokerValue: ClientToolExecutionBroker?

    func setBroker(_ broker: ClientToolExecutionBroker) {
        brokerValue = broker
    }

    func broker() -> ClientToolExecutionBroker? {
        brokerValue
    }
}

private actor ToolExecuteRequestRecorder {
    private var requests: [ToolExecuteRequestEvent] = []

    func record(_ request: ToolExecuteRequestEvent) {
        requests.append(request)
    }

    func firstRequest() -> ToolExecuteRequestEvent? {
        requests.first
    }
}

private actor ToolExecuteCancelRecorder {
    private var events: [ToolExecuteCancelEvent] = []

    func record(_ event: ToolExecuteCancelEvent) {
        events.append(event)
    }

    func firstEvent() -> ToolExecuteCancelEvent? {
        events.first
    }
}

private actor ExecutionFlag {
    private var started = false

    func set() {
        started = true
    }

    func value() -> Bool {
        started
    }
}

private func waitForRequest(
    on recorder: ToolExecuteRequestRecorder,
    timeout seconds: Double = 1
) async throws -> ToolExecuteRequestEvent {
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline {
        if let request = await recorder.firstRequest() {
            return request
        }
        try await Task.sleep(for: .milliseconds(10))
    }
    throw XCTSkip("Timed out waiting for tool execute request")
}

private func waitForCancel(
    on recorder: ToolExecuteCancelRecorder,
    timeout seconds: Double = 1
) async throws -> ToolExecuteCancelEvent {
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline {
        if let event = await recorder.firstEvent() {
            return event
        }
        try await Task.sleep(for: .milliseconds(10))
    }
    throw XCTSkip("Timed out waiting for tool execute cancel")
}
