import AnyLanguageModel
import Foundation
import HTTPTypes
import XCTest
@testable import Valdis

enum AnyLanguageModelFixtureAPI {
    case completions
    case responses
    case anthropic

    var requestPath: String {
        switch self {
        case .completions: "/proxy/v1/chat/completions"
        case .responses: "/proxy/v1/responses"
        case .anthropic: "/proxy/v1/messages"
        }
    }

    func model(transport: any HTTPTransport) throws -> any LanguageModel {
        switch self {
        case .completions, .responses:
            return OpenAILanguageModel(
                baseURL: try XCTUnwrap(URL(string: "https://fixture.invalid/proxy/v1")),
                apiKey: "fixture-key",
                model: "fixture-model",
                apiVariant: self == .completions ? .chatCompletions : .responses,
                transport: transport
            )
        case .anthropic:
            return AnthropicLanguageModel(
                baseURL: try XCTUnwrap(URL(string: "https://fixture.invalid/proxy")),
                apiKey: "fixture-key",
                model: "fixture-model",
                transport: transport
            )
        }
    }

    var options: GenerationOptions {
        var options = GenerationOptions(maximumResponseTokens: 2048)
        switch self {
        case .completions:
            break
        case .responses:
            options[custom: OpenAILanguageModel.self] = .init(
                store: false,
                extraBody: ["include": .array([.string("reasoning.encrypted_content")])]
            )
        case .anthropic:
            options[custom: AnthropicLanguageModel.self] = .init(thinking: .init(budgetTokens: 1024))
        }
        return options
    }

    var toolCallsResponse: String {
        switch self {
        case .completions:
            return #"""
            {
              "id": "chat_1", "object": "chat.completion", "created": 1, "model": "fixture-model",
              "choices": [{"index": 0, "finish_reason": "tool_calls", "message": {
                "role": "assistant", "content": "Checking both cities.",
                "tool_calls": [
                  {"id": "call_1", "type": "function", "function": {"name": "get_weather", "arguments": "{\"city\":\"Paris\"}"}},
                  {"id": "call_2", "type": "function", "function": {"name": "get_weather", "arguments": "{\"city\":\"London\"}"}}
                ]
              }}]
            }
            """#
        case .responses:
            return #"""
            {
              "id": "resp_1", "object": "response", "status": "completed",
              "output": [
                {"type": "reasoning", "id": "rs_1", "summary": [{"type": "summary_text", "text": "Compare both cities."}], "encrypted_content": "opaque-reasoning"},
                {"type": "message", "id": "msg_1", "status": "completed", "role": "assistant", "content": [{"type": "output_text", "text": "Checking both cities.", "annotations": []}]},
                {"type": "function_call", "id": "fc_1", "status": "completed", "call_id": "call_1", "name": "get_weather", "arguments": "{\"city\":\"Paris\"}"},
                {"type": "function_call", "id": "fc_2", "status": "completed", "call_id": "call_2", "name": "get_weather", "arguments": "{\"city\":\"London\"}"}
              ]
            }
            """#
        case .anthropic:
            return #"""
            {
              "id": "msg_1", "type": "message", "role": "assistant", "model": "fixture-model",
              "content": [
                {"type": "thinking", "thinking": "Compare both cities.", "signature": "opaque-signature"},
                {"type": "text", "text": "Checking both cities."},
                {"type": "tool_use", "id": "call_1", "name": "get_weather", "input": {"city": "Paris"}},
                {"type": "tool_use", "id": "call_2", "name": "get_weather", "input": {"city": "London"}}
              ],
              "stop_reason": "tool_use", "stop_sequence": null,
              "usage": {"input_tokens": 20, "output_tokens": 40}
            }
            """#
        }
    }

    var secondToolRound: String {
        switch self {
        case .completions:
            return #"{"id":"chat_next","choices":[{"index":0,"finish_reason":"tool_calls","message":{"role":"assistant","tool_calls":[{"id":"call_3","type":"function","function":{"name":"get_weather","arguments":"{\"city\":\"Rome\"}"}}]}}]}"#
        case .responses:
            return #"{"id":"resp_next","status":"completed","output":[{"type":"function_call","id":"fc_3","status":"completed","call_id":"call_3","name":"get_weather","arguments":"{\"city\":\"Rome\"}"}]}"#
        case .anthropic:
            return #"{"id":"msg_next","type":"message","role":"assistant","model":"fixture-model","content":[{"type":"tool_use","id":"call_3","name":"get_weather","input":{"city":"Rome"}}],"stop_reason":"tool_use","usage":{"input_tokens":50,"output_tokens":15}}"#
        }
    }

    var finalResponse: String {
        switch self {
        case .completions:
            return #"{"id":"chat_2","choices":[{"index":0,"finish_reason":"stop","message":{"role":"assistant","content":"Paris is warmer."}}]}"#
        case .responses:
            return #"{"id":"resp_2","status":"completed","output":[{"type":"message","id":"msg_2","status":"completed","role":"assistant","content":[{"type":"output_text","text":"Paris is warmer.","annotations":[]}]}]}"#
        case .anthropic:
            return #"{"id":"msg_2","type":"message","role":"assistant","model":"fixture-model","content":[{"type":"text","text":"Paris is warmer."}],"stop_reason":"end_turn","usage":{"input_tokens":40,"output_tokens":10}}"#
        }
    }
}

struct AnyLanguageModelFixtureTransport: HTTPTransport {
    struct Request: Sendable {
        let http: HTTPRequest
        let body: Data?
        let timeout: Duration?
    }

    private struct State: Sendable {
        var responses: [Data]
        var requests: [Request] = []
    }

    private let state: LockedValue<State>
    private let status: HTTPResponse.Status
    private let contentType: String

    init(responses: [String], status: HTTPResponse.Status = .ok, contentType: String = "application/json") {
        state = LockedValue(State(responses: responses.map { Data($0.utf8) }))
        self.status = status
        self.contentType = contentType
    }

    var requests: [Request] { state.get().requests }

    func send<Return>(
        request: HTTPRequest,
        body: Data?,
        timeout: Duration?,
        responseHandler: @concurrent (HTTPResponse, HTTPResponseBody) async throws -> Return
    ) async throws -> Return {
        let data = state.withValue { state -> Data? in
            state.requests.append(Request(http: request, body: body, timeout: timeout))
            guard !state.responses.isEmpty else { return nil }
            return state.responses.removeFirst()
        }
        guard let data else {
            throw AppError(code: .inference(.invalidRequest), details: .init([
                "reason": "Unexpected extra request in the non-streaming SDK fixture"
            ]))
        }
        try Task.checkCancellation()
        let responseBody = HTTPResponseBody(AsyncStream<Data> { continuation in
            continuation.yield(data)
            continuation.finish()
        })
        return try await responseHandler(
            HTTPResponse(status: status, headerFields: [.contentType: contentType]),
            responseBody
        )
    }
}

struct AnyLanguageModelFixtureTool: Tool {
    let name = "get_weather"
    let description = "Get the weather in a city."
    let parameters: GenerationSchema
    let executions = LockedValue(0)

    init() throws {
        let schema = #"{"type":"object","properties":{"city":{"type":"string"}},"required":["city"],"additionalProperties":false}"#
        self.init(parameters: try JSONDecoder().decode(GenerationSchema.self, from: Data(schema.utf8)))
    }

    init(parameters: GenerationSchema) {
        self.parameters = parameters
    }

    func call(arguments: GeneratedContent) async throws -> String {
        executions.withValue { $0 += 1 }
        throw AppError(code: .inference(.invalidRequest), details: .init([
            "reason": "Unexpected SDK tool execution in the contract fixture"
        ]))
    }
}
