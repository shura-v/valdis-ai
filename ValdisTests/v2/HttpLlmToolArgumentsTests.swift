import AnyLanguageModel
import Foundation
import XCTest
@testable import Valdis

final class HttpLlmToolArgumentsTests: XCTestCase {
    func testCompletionsRejectsTruncatedToolArguments() async throws {
        try await assertTruncatedArgumentsRejected(.completions)
    }

    func testResponsesRejectsTruncatedToolArguments() async throws {
        try await assertTruncatedArgumentsRejected(.responses)
    }

    private func assertTruncatedArgumentsRejected(_ apiType: LlmAPIType) async throws {
        let arguments = String(decoding: try JSONEncoder().encode(#"{"city":"Paris""#), as: UTF8.self)
        let response: String
        switch apiType {
        case .completions:
            response = #"{"id":"chat_1","choices":[{"index":0,"finish_reason":"tool_calls","message":{"role":"assistant","tool_calls":[{"id":"call_1","type":"function","function":{"name":"get_weather","arguments":\#(arguments)}}]}}]}"#
        case .responses:
            response = #"{"id":"resp_1","status":"completed","output":[{"type":"function_call","id":"fc_1","status":"completed","call_id":"call_1","name":"get_weather","arguments":\#(arguments)}]}"#
        case .anthropic:
            throw AppError(code: .inference(.invalidRequest))
        }
        let transport = AnyLanguageModelFixtureTransport(responses: [response])
        let capability = HttpLlmCapability(
            configuration: try .init(apiType: apiType, baseURL: "https://fixture.invalid/proxy/v1"),
            transport: transport
        )
        let tool = try AnyLanguageModelFixtureTool()
        let transcript = Transcript(entries: [.prompt(.init(segments: [.text(.init(content: "Weather in Paris?"))]))])
        do {
            let result = try await capability.respond(modelID: "fixture-model", transcript: transcript, tools: [tool])
            let returnedArguments = result.transcriptEntries.flatMap { entry -> [String] in
                guard case .toolCalls(let calls) = entry else { return [] }
                return calls.map { $0.arguments.jsonString }
            }
            XCTFail("Truncated full-response tool arguments must fail, not become \(returnedArguments)")
        } catch {
            XCTAssertTrue(error is AppError, "Invalid tool arguments must use AppError")
        }
        XCTAssertEqual(transport.requests.count, 1)
        XCTAssertEqual(tool.executions.get(), 0)
    }
}
