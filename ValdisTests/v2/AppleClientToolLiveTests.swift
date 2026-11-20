#if os(macOS)
import AnyLanguageModel
import FoundationModels
import XCTest
@testable import Valdis

/// Opt in with TEST_RUNNER_VALDIS_APPLE31=1 xcodebuild test … -only-testing:ValdisTests/AppleClientToolLiveTests.
@available(macOS 26, *)
final class AppleClientToolLiveTests: XCTestCase {
    override func setUpWithError() throws {
        try super.setUpWithError()
        try XCTSkipUnless(ProcessInfo.processInfo.environment["VALDIS_APPLE31"] == "1", "Live Apple probe is opt-in")
        let model = FoundationModels.SystemLanguageModel.default
        guard case .available = model.availability, model.supportsLocale(Locale(identifier: "en_US")) else {
            throw ProbeError.unavailable
        }
    }

    func testAppleFoundationInferenceRunner() async throws {
        let probe = ClientLabelProbe()
        let broker = probe.makeBroker()
        let store = ConversationRuntimeStore()
        let storage = try Storage.makeInMemoryTestStorage()
        let provider = ProviderSnapshot(id: UUID(), capability: .llm, kind: .apple, label: "Apple", baseURL: "")
        let state = SessionState(capability: .llm, provider: provider, phase: .connected)
        let host = ToolExecutorClient { _ in
            probe.hostCalls.withValue { $0 += 1 }
            throw ProbeError.hostExecution
        }
        let capability = AppleFoundationLlmCapability(snapshot: provider, runtimeStore: store, toolExecutor: host)
        let session = LlmSession(snapshot: provider, capability: capability, policy: SessionPolicy())
        let prompts = PromptOrchestrator(promptTemplates: .live(appName: "Valdis"))
        let config = PromptConfigResolverFactory.make(tokenCounter: .testValue)
        let runner = InferenceRunner(
            conversationRepo: storage.conversations, messageRepo: storage.messages, runtimeStore: store,
            eventEmitter: TestEventEmitter(), idGenerator: .live,
            inferenceSessions: .init(current: { _ in state }, withSession: { _, body in try await body(session, state) }),
            promptOrchestrator: prompts, promptConfigResolver: config,
            statefulPromptAssembler: AppleStatefulPromptAssembler(
                runtimeStore: store, promptOrchestrator: prompts, promptConfigResolver: config, languageResolver: { "en" }
            ), toolExecutor: host, clientToolExecutionBroker: broker
        )
        let tool = try probe.definition()
        var history: [MessageSnapshot] = []
        for (index, prompt) in probe.prompts.enumerated() {
            let turn = index + 1
            let user = probe.snapshot(text: prompt, role: .user, seq: history.count + 1)
            history.append(user)
            let request = InferenceRequest(
                session: state, conversationId: probe.conversationID, model: ProviderDefaults.LLM.Apple.defaultModelID,
                params: LLMParams(temperature: 0), responseID: probe.responseIDs[index], replyToMessageID: user.id,
                history: history, languageCode: "en", tools: [tool], realtimeClientID: probe.clientID, clientTools: [tool]
            )
            let text = await probe.turn(turn) {
                let events = try await runner.runEvents(request)
                var final: String?
                for await event in events {
                    switch event {
                    case let .completed(message, _): final = message.text
                    case let .failed(payload): throw ProbeError.terminal("\(payload.error)")
                    case .cancelled: throw CancellationError()
                    case let .toolCall(call): print("apple31 runner event: \(call)")
                    case .textDelta: break
                    }
                }
                return try XCTUnwrap(final)
            }
            if let text { history.append(probe.snapshot(text: text, role: .assistant, seq: history.count + 1)) }
            let stored = await AppleFoundationLlmCapability.getConversationSessionBox(runtimeStore: store, conversationID: probe.conversationID)
            let box = try XCTUnwrap(stored)
            let transcript = box.session.transcript
            let definitions = transcript.flatMap { entry -> [String] in
                guard case let .instructions(instructions) = entry else { return [] }
                return instructions.toolDefinitions.map(\.name)
            }
            let utils = AppleTranscriptUtils()
            print("apple31 runner turn \(turn): definitions=\(definitions) nativeTools=\(box.tools.map(\.name)) calls=\(try utils.toolCalls(from: transcript)) outputs=\(utils.toolOutputs(from: transcript))")
        }
        probe.checkExecutions()
    }

    func testAnyLanguageModelSystemLanguageModel() async throws {
        let probe = ClientLabelProbe()
        let broker = probe.makeBroker()
        let tool = try ClientLabelSDKTool(hostCalls: probe.hostCalls)
        let session = AnyLanguageModel.LanguageModelSession(model: AnyLanguageModel.SystemLanguageModel.default, tools: [tool])
        for (index, prompt) in probe.prompts.enumerated() {
            let delegate = HttpLlmToolDelegate(names: [tool.name]) { call in
                let id = try XCTUnwrap(UUID(uuidString: call.id))
                return try await broker.execute(
                    clientId: probe.clientID, conversationID: probe.conversationID, responseID: probe.responseIDs[index],
                    request: ToolExecutionRequest(toolCallID: id, toolName: call.toolName, arguments: call.arguments)
                )
            }
            session.toolExecutionDelegate = delegate
            _ = await probe.turn(index + 1) {
                let reply = try await session.respond(to: prompt, options: .init(temperature: 0, maximumResponseTokens: 128))
                if let error = await delegate.stopReason { throw error }
                return reply.content
            }
        }
        probe.checkExecutions()
    }
}

private enum ProbeError: Error {
    case unavailable, timedOut, hostExecution, terminal(String)
}

private final class ClientLabelProbe: Sendable {
    static let name = "get_project_label"
    static let description = "Look up the client's label for the given project name."
    static let schema = #"{"type":"object","properties":{"project":{"type":"string","description":"Exact project name"}},"required":["project"],"additionalProperties":false}"#
    let conversationID = UUID(), clientID = UUID()
    let responseIDs = [UUID(), UUID()]
    let project = "Cedar-\(Int.random(in: 10000...99999))"
    let label = "Amber-\(UUID().uuidString.prefix(8))"
    let hostCalls = LockedValue(0)
    private let clientCalls = LockedValue(0)
    private let brokerRelay = LockedValue<ClientToolExecutionBroker?>(nil)

    var prompts: [String] { [
        "Remember this project name: \(project). Reply with the project name only. No lookup is needed yet.",
        "Call get_project_label exactly once with the project name from my previous message. Reply with that project name and the exact label returned by the tool."
    ] }

    func definition() throws -> ToolDefinitionDTO {
        try ToolDefinitionDTO(id: Self.name, name: Self.name, display_name: "Project label", description: Self.description,
                              input_schema: .init(data: Data(Self.schema.utf8)), enabled: true, is_device_only: true)
    }

    func snapshot(text: String, role: MessageRole, seq: Int) -> MessageSnapshot {
        MessageSnapshot(id: UUID(), conversationId: conversationID, seq: seq, isDeleted: false, role: role,
                        text: text, createdAt: Date(), updatedAt: Date())
    }

    // Controlled client transport: real broker registration, correlation and result delivery; no WebSocket.
    func makeBroker() -> ClientToolExecutionBroker {
        let broker = ClientToolExecutionBroker { [weak self] client, request in
            guard let self else { throw CancellationError() }
            clientCalls.withValue { $0 += 1 }
            print("apple31 client: tool=\(request.tool_name) args=\(request.arguments) id=\(request.tool_call_id) output=\(label)")
            XCTAssertEqual(client, clientID)
            XCTAssertEqual(request.conversation_id, conversationID)
            XCTAssertEqual(request.response_id, responseIDs[1])
            XCTAssertEqual(request.tool_name, Self.name)
            XCTAssertEqual(request.arguments, .object(["project": .string(project)]))
            try await XCTUnwrap(brokerRelay.get()).handleResult(clientId: client, event: .init(
                request_id: request.request_id, conversation_id: request.conversation_id, response_id: request.response_id,
                tool_call_id: request.tool_call_id, tool_name: request.tool_name, recoverable: false, output: .string(label), error: nil
            ))
        }
        brokerRelay.set(broker)
        return broker
    }

    func turn(_ number: Int, generate: @escaping @Sendable () async throws -> String) async -> String? {
        do {
            let text = try await withThrowingTaskGroup(of: String.self) { group in
                group.addTask { try await generate() }
                group.addTask { try await Task.sleep(for: .seconds(35)); throw ProbeError.timedOut }
                defer { group.cancelAll() }
                let first = try await group.next()
                return try XCTUnwrap(first)
            }
            print("apple31 turn \(number): \(text.debugDescription)")
            XCTAssertTrue(text.contains(project), "Missing project: \(project)")
            if number == 2 { XCTAssertTrue(text.contains(label), "Missing client label: \(label)") }
            return text
        } catch {
            XCTFail("apple31 turn \(number) failed: \(error)")
            return nil
        }
    }

    func checkExecutions() {
        print("apple31 result: project=\(project) label=\(label) client=\(clientCalls.get()) host=\(hostCalls.get())")
        XCTAssertEqual(clientCalls.get(), 1)
        XCTAssertEqual(hostCalls.get(), 0)
    }
}

private struct ClientLabelSDKTool: AnyLanguageModel.Tool {
    let name = ClientLabelProbe.name
    let description = ClientLabelProbe.description
    let parameters: AnyLanguageModel.GenerationSchema
    let hostCalls: LockedValue<Int>

    init(hostCalls: LockedValue<Int>) throws {
        self.hostCalls = hostCalls
        parameters = try JSONDecoder().decode(AnyLanguageModel.GenerationSchema.self, from: Data(ClientLabelProbe.schema.utf8))
    }

    func call(arguments: AnyLanguageModel.GeneratedContent) async throws -> String {
        hostCalls.withValue { $0 += 1 }
        throw ProbeError.hostExecution
    }
}
#endif
