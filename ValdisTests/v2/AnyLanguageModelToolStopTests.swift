import AnyLanguageModel
import Foundation
import XCTest
@testable import Valdis

final class AnyLanguageModelToolStopTests: XCTestCase {
    func testRecoverableOutputContinuesUnderOriginalCallID() async throws {
        let turn = try StopFixture { request in
            let paris = request.arguments == .object(["city": .string("Paris")])
            let result = ToolExecutionResult(toolCallID: request.toolCallID, toolName: request.toolName,
                                             output: .string(paris ? "Weather unavailable in Paris" : "London: 12 C"))
            return paris ? .recoverable(result: result, appError: AppError(code: .inference(.toolExecutionTimedOut))) : .success(result)
        }
        let final = try await turn.respond()
        XCTAssertEqual(final, "Checking both cities.Paris is warmer.")
        XCTAssertEqual(turn.transport.requests.count, 2)
        let data = try XCTUnwrap(turn.transport.requests.last?.body)
        let body = try JSONDecoder().decode(AnyLanguageModel.JSONValue.self, from: data)
        let messages = try XCTUnwrap(body.objectValue?["messages"]?.arrayValue)
        let results = messages.compactMap(\.objectValue).filter { $0["role"] == .string("tool") }
        XCTAssertEqual(results.map { $0["tool_call_id"]?.stringValue }, ["call_1", "call_2"])
        XCTAssertEqual(results.map { $0["content"]?.stringValue }, ["Weather unavailable in Paris", "London: 12 C"])
        XCTAssertEqual(turn.tool.executions.get(), 0)
    }

    func testFatalTimeoutIsNotReturnedAsToolOutput() async throws {
        let turn = try StopFixture { _ in .failure(AppError(code: .inference(.toolExecutionTimedOut))) }
        do {
            _ = try await turn.respond()
            XCTFail("Fatal timeout produced a completed answer")
        } catch let error as AppError {
            XCTAssertEqual(error.code, .inference(.toolExecutionTimedOut))
        }
        assertStopped(turn)
    }

    func testMissingClientOutputStopsBeforeSecondCall() async throws { try await checkClientWait(.missingOutput) }
    func testCancellationDuringClientWaitStopsBeforeSecondCall() async throws { try await checkClientWait(.cancelTurn) }
    func testRevokingClientRequestStopsBeforeSecondCall() async throws { try await checkClientWait(.revokeRequest) }

    private enum ClientWaitEnd { case missingOutput, cancelTurn, revokeRequest }

    private func checkClientWait(_ end: ClientWaitEnd) async throws {
        let sent = expectation(description: "Client received first tool request")
        let abort = end == .cancelTurn ? expectation(description: "Client received abort") : nil
        let first = LockedValue<ToolExecuteRequestEvent?>(nil)
        let broker = ClientToolExecutionBroker(sendRequest: { _, event in
            first.set(event)
            sent.fulfill()
        }, sendAbort: { _, _ in abort?.fulfill() })
        let client = UUID(), conversation = UUID(), response = UUID()
        let turn = try StopFixture { request in
            try await broker.execute(clientId: client, conversationID: conversation, responseID: response, request: request)
        }
        let task = Task<String, Error> { () async throws -> String in try await turn.respond() }
        defer { task.cancel() }
        await fulfillment(of: [sent], timeout: 2)
        let request = try XCTUnwrap(first.get())
        switch end {
        case .cancelTurn:
            task.cancel()
        case .revokeRequest:
            await broker.cancelPending(requestID: request.request_id)
        case .missingOutput:
            await broker.handleResult(clientId: client, event: .init(
                request_id: request.request_id, conversation_id: conversation, response_id: response,
                tool_call_id: request.tool_call_id, tool_name: request.tool_name,
                recoverable: false, output: nil, error: nil
            ))
        }
        do {
            _ = try await task.value
            XCTFail("Stopped turn produced a completed answer")
        } catch let error as AppError {
            XCTAssertEqual(error.code, end == .missingOutput ? .realtime(.invalidPayload) : .inference(.cancelled))
        }
        if let abort { await fulfillment(of: [abort], timeout: 2) }
        let pending = await broker.pendingClientIDs(responseID: response)
        XCTAssertTrue(pending.isEmpty)
        assertStopped(turn)
    }

    private func assertStopped(_ turn: StopFixture, file: StaticString = #filePath, line: UInt = #line) {
        let calls = turn.calls.get()
        XCTAssertEqual(calls, ["call_1"], file: file, line: line)
        XCTAssertEqual(turn.transport.requests.count, 1, file: file, line: line)
        XCTAssertEqual(turn.tool.executions.get(), 0, file: file, line: line)
    }
}

private struct StopFixture: Sendable {
    let execute: @Sendable (ToolExecutionRequest) async throws -> ToolExecutionOutcome
    let calls = LockedValue<[String]>([])
    let tool: AnyLanguageModelFixtureTool
    let transport: AnyLanguageModelFixtureTransport

    init(execute: @escaping @Sendable (ToolExecutionRequest) async throws -> ToolExecutionOutcome) throws {
        self.execute = execute
        tool = try AnyLanguageModelFixtureTool()
        let api = AnyLanguageModelFixtureAPI.completions
        transport = AnyLanguageModelFixtureTransport(responses: [api.toolCallsResponse, api.finalResponse])
    }

    func respond() async throws -> String {
        let capability = HttpLlmCapability(configuration: try .init(apiType: .completions, baseURL: "https://fixture.invalid/proxy/v1"), transport: transport)
        let envelope = PromptEnvelope(mode: .text, language: .appPreferred, history: [.init(role: .user, content: "Compare Paris and London.")])
        return try await capability.respond(modelID: "fixture-model", to: envelope, tools: [tool]) { call in
            calls.withValue { $0.append(call.id) }
            return try await execute(.init(toolCallID: UUID(), toolName: call.toolName, arguments: call.arguments))
        }
    }
}
