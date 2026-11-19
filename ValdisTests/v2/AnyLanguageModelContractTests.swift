import AnyLanguageModel
import Foundation
import HTTPTypes
import Logging
import XCTest
@testable import Valdis

final class AnyLanguageModelContractTests: XCTestCase {
    private typealias JSON = AnyLanguageModel.JSONValue

    func testCompletionsTurn() async throws { try await check(.completions) }
    func testResponsesTurn() async throws { try await check(.responses) }
    func testAnthropicTurn() async throws { try await check(.anthropic) }

    func testCompletionsStoresOneFinalMessageAfterTools() async throws {
        let api = AnyLanguageModelFixtureAPI.completions
        let upstream = AnyLanguageModelFixtureTransport(responses: [api.toolCallsResponse, api.finalResponse])
        let storage = try Storage.makeInMemoryTestStorage()
        let emitter = TestEventEmitter()
        let handler = InferenceResponseLifecycleHandler(
            conversationRepo: storage.conversations, messageRepo: storage.messages, eventEmitter: emitter,
            logger: .init(label: "CompletionsTransportTest"), titleGenerator: nil
        )
        let conversationID = UUID(), responseID = UUID(), now = Date()
        try await storage.conversations.upsert(ConversationSnapshot(id: conversationID, title: "Weather", createdAt: now, lastActivityAt: now, state: .streaming))
        let request = InferenceRequest(session: .init(capability: .llm, provider: nil, phase: .idle), conversationId: conversationID, model: "fixture-model", params: nil, responseID: responseID)
        let transport = HttpLlmTransport(apiType: .completions, apiKey: "", upstream: upstream)
        let tool = try AnyLanguageModelFixtureTool()
        let session = LanguageModelSession(model: try api.model(transport: transport), tools: [tool])
        let delegate = WeatherDelegate(transport: upstream)
        session.toolExecutionDelegate = delegate
        let final = try await session.respond(to: "Compare Paris and London.", options: api.options)
        let events = await delegate.events
        XCTAssertEqual(events, ["1:call_1:get_weather:Paris", "1:call_2:get_weather:London"])
        XCTAssertEqual(upstream.requests.count, 2)
        XCTAssertEqual(tool.executions.get(), 0)

        await handler.handle(event: .completed(
            message: .init(conversationID: conversationID, messageID: UUID(), seq: 1, role: .assistant, text: final.content, createdAt: now, updatedAt: now),
            completion: .init(conversationID: conversationID, responseID: responseID, updatedAt: now)
        ), request: request, responseId: responseID)
        let history = try await storage.messages.historySnapshots(conversationId: conversationID)
        let published = await emitter.createdMessages
        XCTAssertEqual(history.map(\.text), ["Checking both cities.Paris is warmer."])
        XCTAssertEqual(published.map(\.text), history.map(\.text))
    }

    private func check(_ api: AnyLanguageModelFixtureAPI) async throws {
        let transport = AnyLanguageModelFixtureTransport(responses: [api.toolCallsResponse, api.secondToolRound, api.finalResponse])
        let tool = try AnyLanguageModelFixtureTool()
        let session = LanguageModelSession(model: try api.model(transport: transport), tools: [tool])
        let delegate = WeatherDelegate(transport: transport)
        session.toolExecutionDelegate = delegate
        let prompt = "Compare the weather in Paris and London."
        let final = try await session.respond(to: prompt, options: api.options)
        XCTAssertEqual(final.content, "Checking both cities.Paris is warmer.")
        XCTAssertEqual(tool.executions.get(), 0)
        let events = await delegate.events
        XCTAssertEqual(events, ["1:call_1:get_weather:Paris", "1:call_2:get_weather:London", "2:call_3:get_weather:Rome"])
        XCTAssertEqual(transport.requests.count, 3)
        for (index, request) in transport.requests.enumerated() {
            XCTAssertEqual(request.http.method, .post)
            XCTAssertEqual(request.http.path, api.requestPath)
            let data = try XCTUnwrap(request.body)
            let attachment = XCTAttachment(data: data, uniformTypeIdentifier: "public.json")
            attachment.name = "HTTP request \(index + 1)"; attachment.lifetime = .keepAlways
            add(attachment)
            let body = try XCTUnwrap(JSONDecoder().decode(JSON.self, from: data).objectValue)
            XCTAssertEqual(body["model"], .string("fixture-model"))
            if let stream = body["stream"] { XCTAssertEqual(stream, .bool(false)) }
            guard index > 0 else { continue }
            try assertReplay(api, body: body, includesRome: index == 2, prompt: prompt)
        }
    }

    private func assertReplay(_ api: AnyLanguageModelFixtureAPI, body: [String: JSON], includesRome: Bool, prompt: String) throws {
        let ids = includesRome ? ["call_1", "call_2", "call_3"] : ["call_1", "call_2"]
        let values = includesRome ? ["Paris: 21 C", "London: 12 C", "Rome: 25 C"] : ["Paris: 21 C", "London: 12 C"]
        let messages = try XCTUnwrap(body[api == .responses ? "input" : "messages"]?.arrayValue).compactMap(\.objectValue)
        let users = messages.filter { $0["role"] == .string("user") }
        let assistants = messages.filter { $0["role"] == .string("assistant") }
        // Anthropic sends tool_result blocks under the user role, not as new user prompts.
        XCTAssertEqual(users.count, api == .anthropic ? (includesRome ? 3 : 2) : 1)
        let userContent = users.first?["content"]
        XCTAssertEqual(userContent?.stringValue ?? userContent?.arrayValue?.first?.objectValue?["text"]?.stringValue, prompt)
        switch api {
        case .completions:
            let calls = assistants.flatMap { $0["tool_calls"]?.arrayValue ?? [] }
            XCTAssertEqual(calls.map { $0.objectValue?["id"]?.stringValue }, ids)
            XCTAssertEqual(assistants.first?["content"], .string("Checking both cities."))
            let outputs = messages.filter { $0["role"] == .string("tool") }
            XCTAssertEqual(outputs.map { $0["tool_call_id"]?.stringValue }, ids)
            XCTAssertEqual(outputs.map { $0["content"]?.stringValue }, values)
        case .responses:
            let items = try XCTUnwrap(JSONDecoder().decode(JSON.self, from: Data(api.toolCallsResponse.utf8)).objectValue?["output"]?.arrayValue)
            XCTAssertEqual(messages.filter { $0["type"] == .string("reasoning") }.map(JSON.object), [items[0]])
            XCTAssertEqual(assistants.map(JSON.object), [items[1]])
            let calls = messages.filter { $0["type"] == .string("function_call") }
            let outputs = messages.filter { $0["type"] == .string("function_call_output") }
            XCTAssertEqual(calls.map { $0["call_id"]?.stringValue }, ids)
            XCTAssertEqual(outputs.map { $0["call_id"]?.stringValue }, ids)
            XCTAssertEqual(outputs.map { $0["output"]?.stringValue }, values)
            XCTAssertEqual(body["store"], .bool(false))
            XCTAssertNil(body["previous_response_id"])
        case .anthropic:
            let original = try XCTUnwrap(JSONDecoder().decode(JSON.self, from: Data(api.toolCallsResponse.utf8)).objectValue?["content"])
            XCTAssertEqual(assistants.first?["content"], original)
            let calls = assistants.flatMap { $0["content"]?.arrayValue ?? [] }.compactMap(\.objectValue).filter { $0["type"] == .string("tool_use") }
            XCTAssertEqual(calls.map { $0["id"]?.stringValue }, ids)
            let outputs = users.dropFirst().flatMap { $0["content"]?.arrayValue ?? [] }.compactMap(\.objectValue)
            XCTAssertEqual(outputs.map { $0["tool_use_id"]?.stringValue }, ids)
            XCTAssertEqual(outputs.map { $0["content"]?.arrayValue?.first?.objectValue?["text"]?.stringValue }, values)
        }
    }
}

private actor WeatherDelegate: ToolExecutionDelegate {
    let transport: AnyLanguageModelFixtureTransport
    private(set) var events: [String] = []

    init(transport: AnyLanguageModelFixtureTransport) {
        self.transport = transport
    }

    func toolCallDecision(for call: Transcript.ToolCall, in session: LanguageModelSession) async -> ToolExecutionDecision {
        guard let city = try? call.arguments.value(String.self, forProperty: "city"),
              let degrees = ["Paris": 21, "London": 12, "Rome": 25][city] else { return .stop }
        events.append("\(transport.requests.count):\(call.id):\(call.toolName):\(city)")
        return .provideOutput([.text(.init(content: "\(city): \(degrees) C"))])
    }
}
