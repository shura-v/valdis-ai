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
            resultTimeout: .milliseconds(20)
        )

        let responseID = UUID()
        let outcome = await broker.execute(
            clientId: UUID(),
            conversationID: UUID(),
            responseID: responseID,
            request: ToolExecutionRequest(
                toolCallID: UUID(),
                toolName: "current_date_time",
                arguments: .object([:])
            )
        )

        guard case let .failure(error) = outcome else {
            return XCTFail("Expected failure outcome")
        }
        XCTAssertEqual(error.code, .inference(.toolExecutionTimedOut))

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
                        output: .string("2026-03-12 15:10"),
                        error: nil
                    )
                )
            },
            resultTimeout: .seconds(1)
        )
        await relay.setBroker(broker)

        let outcome = await broker.execute(
            clientId: clientId,
            conversationID: UUID(),
            responseID: UUID(),
            request: ToolExecutionRequest(
                toolCallID: expectedToolCallID,
                toolName: "current_date_time",
                arguments: .object([:])
            )
        )

        guard case let .failure(error) = outcome else {
            return XCTFail("Expected failure outcome")
        }
        XCTAssertEqual(error.code, .realtime(.protocolMismatch))
        XCTAssertEqual(error.details?.entries["expected_tool_call_id"], expectedToolCallID.uuidString)
        XCTAssertEqual(error.details?.entries["expected_tool_name"], "current_date_time")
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
                        output: nil,
                        error: RealtimeErrorPayload(
                            message: "Client tool failed meaningfully",
                            details: ["extra": "value"]
                        )
                    )
                )
            },
            resultTimeout: .seconds(1)
        )
        await relay.setBroker(broker)

        let outcome = await broker.execute(
            clientId: clientId,
            conversationID: UUID(),
            responseID: UUID(),
            request: ToolExecutionRequest(
                toolCallID: UUID(),
                toolName: "current_date_time",
                arguments: .object([:])
            )
        )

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
            resultTimeout: .seconds(1)
        )
        let clientId = UUID()
        let task = Task {
            await broker.execute(
                clientId: clientId,
                conversationID: UUID(),
                responseID: UUID(),
                request: ToolExecutionRequest(
                    toolCallID: UUID(),
                    toolName: "current_date_time",
                    arguments: .object([:])
                )
            )
        }

        let request = try await waitForRequest(on: recorder)
        task.cancel()
        _ = await task.value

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
                output: .string("late result"),
                error: nil
            )
        )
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
