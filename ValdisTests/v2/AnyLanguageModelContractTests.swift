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
