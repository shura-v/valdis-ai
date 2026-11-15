import AnyLanguageModel
import Foundation
import HTTPTypes
import XCTest
@testable import Valdis

final class AnyLanguageModelContractTests: XCTestCase {
    func testCompletionsStopPreservesLeadingTextAndCallsWithoutExecutingTools() async throws {
        try await assertStoppedRound(.completions)
    }

    func testResponsesStopPreservesLeadingTextAndCallsWithoutExecutingTools() async throws {
        try await assertStoppedRound(.responses)
    }

    func testAnthropicStopPreservesLeadingTextAndCallsWithoutExecutingTools() async throws {
        try await assertStoppedRound(.anthropic)
    }

    func testResponsesContinuationPreservesReasoningAndRealToolOutputs() async throws {
        let body = try await continuationRequest(.responses)
        let input = try XCTUnwrap(body["input"]?.arrayValue)
        let reasoning = input.filter { $0.objectValue?["type"] == .string("reasoning") }
        XCTAssertEqual(reasoning, [.object([
            "type": .string("reasoning"),
            "id": .string("rs_1"),
            "summary": .array([.object([
                "type": .string("summary_text"), "text": .string("Compare both cities.")
            ])]),
            "encrypted_content": .string("opaque-reasoning")
        ])], "Внешний tool loop должен получить reasoning обратно в следующий запрос")

        let calls = input.filter { $0.objectValue?["type"] == .string("function_call") }
        XCTAssertEqual(calls.map { $0.objectValue?["call_id"] }, [.string("call_1"), .string("call_2")])
        for (call, city) in zip(calls, ["Paris", "London"]) {
            XCTAssertEqual(call.objectValue?["name"], .string("get_weather"))
            let arguments = try XCTUnwrap(call.objectValue?["arguments"]?.stringValue)
            XCTAssertEqual(try decodeJSON(arguments), .object(["city": .string(city)]))
        }
        let outputs = input.filter { $0.objectValue?["type"] == .string("function_call_output") }
        XCTAssertEqual(outputs.map { $0.objectValue?["call_id"] }, [.string("call_1"), .string("call_2")])
        XCTAssertEqual(outputs.map { $0.objectValue?["output"] }, [.string("Paris: 21 C"), .string("London: 12 C")])
        XCTAssertEqual(input.filter { $0.objectValue?["role"] == .string("user") }.count, 1)
        XCTAssertEqual(body["store"], .bool(false))
        XCTAssertNil(body["previous_response_id"], "Fixture проверяет stateless replay полного контекста")
    }

    func testAnthropicContinuationPreservesSignedThinkingAndRealToolOutputs() async throws {
        let body = try await continuationRequest(.anthropic)
        let messages = try XCTUnwrap(body["messages"]?.arrayValue)
        XCTAssertEqual(messages.first?.objectValue?["role"], .string("user"))
        let assistants = messages.filter { $0.objectValue?["role"] == .string("assistant") }
        XCTAssertEqual(assistants.count, 1)
        let assistant = try XCTUnwrap(assistants.first)
        let content = try XCTUnwrap(assistant.objectValue?["content"]?.arrayValue)
        XCTAssertEqual(content.map { $0.objectValue?["type"] }, [
            .string("thinking"), .string("text"), .string("tool_use"), .string("tool_use")
        ])
        XCTAssertEqual(content.first, .object([
            "type": .string("thinking"),
            "thinking": .string("Compare both cities."),
            "signature": .string("opaque-signature")
        ]))
        let calls = content.filter { $0.objectValue?["type"] == .string("tool_use") }
        XCTAssertEqual(calls.map { $0.objectValue?["id"] }, [.string("call_1"), .string("call_2")])
        XCTAssertEqual(calls.map { $0.objectValue?["input"] }, [
            .object(["city": .string("Paris")]), .object(["city": .string("London")])
        ])
        let userMessages = messages.filter { $0.objectValue?["role"] == .string("user") }
        let outputs = try userMessages.dropFirst().flatMap { message in
            try XCTUnwrap(message.objectValue?["content"]?.arrayValue)
        }
        XCTAssertEqual(outputs.map { $0.objectValue?["type"] }, [.string("tool_result"), .string("tool_result")])
        XCTAssertEqual(outputs.map { $0.objectValue?["tool_use_id"] }, [.string("call_1"), .string("call_2")])
        let resultTexts = outputs.map { output in
            output.objectValue?["content"]?.arrayValue?.compactMap { $0.objectValue?["text"]?.stringValue }.joined()
        }
        XCTAssertEqual(resultTexts, ["Paris: 21 C", "London: 12 C"])
    }

    private func assertStoppedRound(_ api: AnyLanguageModelFixtureAPI) async throws {
        let transport = AnyLanguageModelFixtureTransport(responses: [api.toolCallsResponse])
        let model = try api.model(transport: transport)
        let tool = try AnyLanguageModelFixtureTool()
        let response = try await respond(model: model, tool: tool, entries: initialHistory, options: api.options)

        XCTAssertEqual(transport.requests.count, 1, "SDK не должен продолжать генерацию самостоятельно")
        XCTAssertEqual(tool.executions.get(), 0)
        try assertRequests(transport, api: api)
        try assertCalls(response.transcriptEntries)
        let publicText = response.transcriptEntries.compactMap { entry -> String? in
            guard case let .response(response) = entry else { return nil }
            return response.segments.compactMap { segment -> String? in
                guard case let .text(text) = segment else { return nil }
                return text.content
            }.joined()
        }.joined()
        // Either public result representation is sufficient; private metadata is not.
        XCTAssertTrue([response.content, publicText].contains("Checking both cities."),
                      "Leading text потерян публичным non-streaming respond + stop")
        XCTAssertFalse(response.transcriptEntries.contains { if case .toolOutput = $0 { true } else { false } })
    }

    private func continuationRequest(_ api: AnyLanguageModelFixtureAPI) async throws -> [String: AnyLanguageModel.JSONValue] {
        let transport = AnyLanguageModelFixtureTransport(responses: [api.toolCallsResponse, api.finalResponse])
        let model = try api.model(transport: transport)
        let tool = try AnyLanguageModelFixtureTool()
        let first = try await respond(model: model, tool: tool, entries: initialHistory, options: api.options)
        XCTAssertEqual(transport.requests.count, 1)
        try assertCalls(first.transcriptEntries)

        // Preserve SDK entries opaquely, then add results supplied by the app-owned tool loop.
        let entries = initialHistory + Array(first.transcriptEntries) + [
            .toolOutput(.init(id: "call_1", toolName: "get_weather", segments: [.text(.init(content: "Paris: 21 C"))])),
            .toolOutput(.init(id: "call_2", toolName: "get_weather", segments: [.text(.init(content: "London: 12 C"))]))
        ]
        let final = try await respond(model: model, tool: tool, entries: entries, options: api.options)
        XCTAssertEqual(final.content, "Paris is warmer.")
        XCTAssertEqual(transport.requests.count, 2)
        XCTAssertEqual(tool.executions.get(), 0)
        try assertRequests(transport, api: api)
        let request = try XCTUnwrap(transport.requests.dropFirst().first)
        let data = try XCTUnwrap(request.body)
        let rawBody = String(decoding: data, as: UTF8.self)
        XCTAssertFalse(rawBody.contains("The tool call was not executed."))
        XCTAssertFalse(rawBody.contains("MUST_NOT_BE_APPENDED"))
        return try XCTUnwrap(JSONDecoder().decode(AnyLanguageModel.JSONValue.self, from: data).objectValue)
    }

    private var initialHistory: [Transcript.Entry] {
        [.prompt(.init(segments: [.text(.init(content: "Compare the weather in Paris and London."))]))]
    }

    private func respond(
        model: any LanguageModel,
        tool: AnyLanguageModelFixtureTool,
        entries: [Transcript.Entry],
        options: GenerationOptions
    ) async throws -> LanguageModelSession.Response<String> {
        let session = LanguageModelSession(model: model, tools: [tool], transcript: Transcript(entries: entries))
        session.toolExecutionDelegate = AnyLanguageModelStopDelegate()
        return try await model.respond(
            within: session,
            to: Prompt("MUST_NOT_BE_APPENDED"),
            generating: String.self,
            includeSchemaInPrompt: false,
            options: options
        )
    }

    private func assertCalls(_ entries: ArraySlice<Transcript.Entry>) throws {
        let calls = entries.flatMap { entry -> [Transcript.ToolCall] in
            guard case let .toolCalls(calls) = entry else { return [] }
            return Array(calls)
        }
        XCTAssertEqual(calls.map(\.id), ["call_1", "call_2"])
        XCTAssertEqual(calls.map(\.toolName), ["get_weather", "get_weather"])
        for (call, city) in zip(calls, ["Paris", "London"]) {
            XCTAssertEqual(try decodeJSON(call.arguments.jsonString), .object(["city": .string(city)]))
        }
    }

    private func assertRequests(_ transport: AnyLanguageModelFixtureTransport, api: AnyLanguageModelFixtureAPI) throws {
        for request in transport.requests {
            XCTAssertEqual(request.http.method, .post)
            XCTAssertEqual(request.http.path, api.requestPath)
            let data = try XCTUnwrap(request.body)
            let body = try XCTUnwrap(JSONDecoder().decode(AnyLanguageModel.JSONValue.self, from: data).objectValue)
            if let stream = body["stream"] {
                XCTAssertEqual(stream, .bool(false), "Допускается только non-streaming HTTP")
            }
            XCTAssertEqual(body["model"], .string("fixture-model"))
            XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("MUST_NOT_BE_APPENDED"))
        }
    }

    private func decodeJSON(_ text: String) throws -> AnyLanguageModel.JSONValue {
        try JSONDecoder().decode(AnyLanguageModel.JSONValue.self, from: Data(text.utf8))
    }
}
