import AnyLanguageModel
import Foundation
import HTTPTypes
import XCTest
@testable import Valdis

final class HttpLlmToolArgumentsTests: XCTestCase {
    func testCompletionsRejectsTruncatedSecondCallBeforeExecutingEitherTool() async throws {
        try await assertInvalidSecondCall(.completions, response: truncated(.completions))
    }

    func testResponsesRejectsTruncatedSecondCallBeforeExecutingEitherTool() async throws {
        try await assertInvalidSecondCall(.responses, response: truncated(.responses))
    }

    func testNestedResponsesCallRejectsTrailingCommaInInput() async throws {
        let response = #"{"id":"resp_1","status":"completed","output":[{"type":"function_call","call_id":"call_1","name":"get_weather","arguments":{"city":"Paris"}},{"type":"message","content":[{"type":"tool_use","id":"call_2","name":"get_weather","input":"{\"city\":\"London\",}"}]}]}"#
        try await assertInvalidSecondCall(.responses, response: response)
    }

    func testResponsesRejectsCallIDSharedByTopLevelAndNestedTools() async throws {
        let response = #"{"id":"resp_1","status":"completed","output":[{"type":"function_call","id":"fc_1","call_id":"call_1","name":"get_weather","arguments":{"city":"Paris"}},{"type":"message","content":[{"type":"tool_use","id":"call_1","name":"get_weather","input":{"city":"London"}}]}]}"#
        try await assertInvalidSecondCall(.responses, response: response, code: .provider(.invalidResponse))
    }

    func testStringArgumentsMustContainAnObjectBeforeEitherCallExecutes() async throws {
        for (type, fixture): (LlmAPIType, AnyLanguageModelFixtureAPI) in [(.completions, .completions), (.responses, .responses)] {
            for scalar in ["[]", "null", "42"] {
                let response = fixture.toolCallsResponse.replacingOccurrences(of: #"{\"city\":\"London\"}"#, with: scalar)
                try await assertInvalidSecondCall(type, response: response)
            }
        }
    }

    func testAnthropicRequiresExplicitObjectInput() async throws {
        let fixture = AnyLanguageModelFixtureAPI.anthropic.toolCallsResponse
        for replacement in ["", #", "input": null"#, #", "input": "{}""#] {
            let response = fixture.replacingOccurrences(of: #", "input": {"city": "London"}"#, with: replacement)
            try await assertInvalidSecondCall(.anthropic, response: response)
        }
        let empty = fixture.replacingOccurrences(of: #"{"city": "London"}"#, with: "{}")
        try HttpLlmResponseValidation.validate(in: Data(empty.utf8), apiType: .anthropic)
    }

    func testLossyNumberInSecondCallStopsAllThreeAPIsBeforeEitherExecution() async throws {
        for (type, fixture): (LlmAPIType, AnyLanguageModelFixtureAPI) in [(.completions, .completions), (.responses, .responses), (.anthropic, .anthropic)] {
            let city = type == .anthropic ? #""London""# : #"\"London\""#
            let response = fixture.toolCallsResponse.replacingOccurrences(of: city, with: "[9007199254740993]")
            for lossy in ["9007199254740993", "9.007199254740993e15", "-9223372036854775809", "1e-400", "0.99999999999999999", "0.123456789012345678901234567890123456789"] {
                try await assertInvalidSecondCall(type, response: response.replacingOccurrences(of: "9007199254740993", with: lossy))
            }
            for exact in ["9007199254740992", "1.2300e-1", "-0.00", "2e-200"] {
                try HttpLlmResponseValidation.validate(in: Data(response.replacingOccurrences(of: "9007199254740993", with: exact).utf8), apiType: type)
            }
        }
    }

    func testMalformedOuterJSONAndCompletionsErrorNeverExecuteTools() async throws {
        let malformed = AnyLanguageModelFixtureAPI.anthropic.toolCallsResponse.replacingOccurrences(of: #""city": "London"}"#, with: #""city": "London",}"#)
        try await assertInvalidSecondCall(.anthropic, response: malformed, code: .inference(.decodingFailure))
        let errored = AnyLanguageModelFixtureAPI.completions.toolCallsResponse.replacingOccurrences(of: #""finish_reason": "tool_calls""#, with: #""finish_reason": "error""#)
        try await assertInvalidSecondCall(.completions, response: errored, code: .provider(.invalidResponse))
    }

    func testResponsesRequiresCallIDBeforeEitherToolExecutes() async throws {
        let response = AnyLanguageModelFixtureAPI.responses.toolCallsResponse.replacingOccurrences(of: #""call_id": "call_2", "#, with: "")
        try await assertInvalidSecondCall(.responses, response: response, code: .provider(.invalidResponse))
    }

    func testValidResponsesReachSDKHandlerByteForByte() async throws {
        let fixtures: [(LlmAPIType, AnyLanguageModelFixtureAPI)] = [(.completions, .completions), (.responses, .responses)]
        for (apiType, fixture) in fixtures {
            let original = fixture.toolCallsResponse + "\n "
            let upstream = AnyLanguageModelFixtureTransport(responses: [original])
            let transport = HttpLlmTransport(apiType: apiType, apiKey: "", upstream: upstream)
            let request = HTTPRequest(method: .post, scheme: "https", authority: "fixture.invalid", path: fixture.requestPath)
            let received = try await transport.send(request: request, body: nil, timeout: nil) { _, body in
                try await body.collect()
            }
            XCTAssertEqual(received, Data(original.utf8))
            XCTAssertEqual(upstream.requests.count, 1)
        }
    }

    private func truncated(_ fixture: AnyLanguageModelFixtureAPI) -> String {
        fixture.toolCallsResponse.replacingOccurrences(of: #"\"London\"}"#, with: #"\"London\""#)
    }

    private func assertInvalidSecondCall(_ apiType: LlmAPIType, response: String, code: AppErrorCode = .inference(.toolExecutionInvalidInput)) async throws {
        let upstream = AnyLanguageModelFixtureTransport(responses: [response])
        let capability = HttpLlmCapability(
            configuration: try .init(apiType: apiType, baseURL: "https://fixture.invalid/proxy/v1"), transport: upstream
        )
        let transport = try await capability.authorizedTransport()
        let model = try capability.languageModel(modelID: "fixture-model", apiKey: "", transport: transport)
        let tool = try AnyLanguageModelFixtureTool()
        // Leave the SDK's default execution enabled: a late check could execute the first call.
        let session = LanguageModelSession(model: model, tools: [tool])
        do {
            _ = try await session.respond(to: "Compare the two cities.")
            XCTFail("The round must fail before either tool executes")
        } catch {
            XCTAssertEqual((error as? AppError)?.code, code, "\(error)")
        }
        XCTAssertEqual(tool.executions.get(), 0)
        XCTAssertEqual(upstream.requests.count, 1)
    }
}
