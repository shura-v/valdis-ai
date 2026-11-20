#if os(macOS)
import AnyLanguageModel
import FoundationModels
import XCTest
@testable import Valdis

private typealias SDKSession = AnyLanguageModel.LanguageModelSession
private typealias SDKTranscript = AnyLanguageModel.Transcript

@available(macOS 26, *)
final class AppleRecoveryLiveTests: XCTestCase {
    override func setUpWithError() throws {
        try super.setUpWithError()
        try XCTSkipUnless(ProcessInfo.processInfo.environment["VALDIS_APPLE32"] == "1", "Apple §3.2 live probe is opt-in")
        let model = AnyLanguageModel.SystemLanguageModel.default
        print("apple32 availability=\(model.availability) en_US=\(model.supportsLocale(Locale(identifier: "en_US"))) context=\(model.contextSize)")
        guard case .available = model.availability, model.supportsLocale(Locale(identifier: "en_US")) else {
            throw ProbeFailure.unavailable
        }
    }

    func testSDKStopDuringPendingClientTool() async throws {
        let client = UUID(), conversation = UUID(), responseA = UUID()
        let late = "Late-\(UUID())"
        let sent = LockedValue<ToolExecuteRequestEvent?>(nil)
        let aborted = LockedValue<[UUID]>([])
        let broker = ClientToolExecutionBroker(sendRequest: { id, request in
            XCTAssertEqual(id, client)
            sent.set(request)
        }, sendAbort: { _, event in aborted.withValue { $0.append(event.request_id) } })
        let tool = try AnyLanguageModelFixtureTool()
        let session = SDKSession(model: AnyLanguageModel.SystemLanguageModel.default, tools: [tool])
        let delegate = HttpLlmToolDelegate(names: [tool.name]) { call in
            let id = try XCTUnwrap(UUID(uuidString: call.id))
            return try await broker.execute(clientId: client, conversationID: conversation, responseID: responseA,
                                            request: .init(toolCallID: id, toolName: call.toolName, arguments: call.arguments))
        }
        session.toolExecutionDelegate = delegate
        let a = Task {
            let raw: Result<String, Error>
            do {
                let response = try await session.respond(to: "Call get_weather for Paris. Report the exact weather returned by the tool.", options: .init(temperature: 0, maximumResponseTokens: 64))
                raw = .success(response.content)
            } catch {
                raw = .failure(error)
            }

            // Mirror the HTTP bridge inside A so the cancellation check observes A's task.
            let outcome: Result<String, AppError>
            do {
                let content = try raw.get()
                if let error = await delegate.stopReason { throw error }
                try Task.checkCancellation()
                outcome = .success(content)
            } catch {
                outcome = .failure(AppError.from(error))
            }
            return (raw: raw, outcome: outcome)
        }
        defer { a.cancel() }
        let deadline = ContinuousClock.now + .seconds(25)
        while sent.get() == nil, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(30)) }
        guard let request = sent.get() else {
            a.cancel()
            print("apple32 A never pending; raw=\(await a.value.raw)")
            throw ProbeFailure.noPending
        }
        let pending = await broker.pendingClientIDs(responseID: responseA)
        XCTAssertEqual(pending, [client]); XCTAssertEqual(request.response_id, responseA)
        XCTAssertEqual(request.conversation_id, conversation); XCTAssertEqual(request.tool_name, tool.name)
        print("apple32 pending A conversation=\(conversation) response=\(responseA) request=\(request.request_id) call=\(request.tool_call_id)")
        a.cancel()
        await broker.cancelPending(responseID: responseA)
        let observation = await a.value
        let stop = await delegate.stopReason
        print("apple32 A raw=\(observation.raw) outcome=\(observation.outcome) delegateStop=\(String(describing: stop)) aborts=\(aborted.get())")
        switch observation.outcome {
        case let .failure(error): XCTAssertEqual(error.code, .inference(.cancelled))
        case let .success(content): XCTFail("Accepted A after stop: \(content.debugDescription)")
        }
        XCTAssertEqual(stop?.code, .inference(.cancelled))
        XCTAssertEqual(aborted.get(), [request.request_id])
        let remaining = await broker.pendingClientIDs(responseID: responseA)
        XCTAssertTrue(remaining.isEmpty)
        let bDelegate = HttpLlmToolDelegate(names: [], execute: nil)
        session.toolExecutionDelegate = bDelegate
        let prompt = "No weather lookup needed. What is two plus three? Reply with only the number."
        let b = Task { try await session.respond(to: prompt, options: .init(temperature: 0, maximumResponseTokens: 64)).content }
        await broker.handleResult(clientId: client, event: .init(request_id: request.request_id, conversation_id: conversation,
            response_id: responseA, tool_call_id: request.tool_call_id, tool_name: request.tool_name, recoverable: false, output: .string(late), error: nil))
        let result = await b.result
        let encoded = String(decoding: try JSONEncoder().encode(session.transcript), as: UTF8.self)
        print("apple32 B sameSession raw=\(result) transcriptEntries=\(session.transcript.count) lateMarkerPresent=\(encoded.contains(late)) hostCalls=\(tool.executions.get())")
        XCTAssertFalse(encoded.contains(late)); XCTAssertEqual(tool.executions.get(), 0)
        let answer = try result.get()
        XCTAssertFalse(answer.contains(late)); XCTAssertTrue(answer.contains("5") || answer.localizedCaseInsensitiveContains("five"))
        let stopB = await bDelegate.stopReason
        XCTAssertNil(stopB)
    }

    func testSDKOverflowRebuildFromSavedCheckpoint() async throws {
        let fixture = try await SavedConversation()
        let marker = "Birch-\(UUID().uuidString.prefix(8))"
        let archive = String(repeating: " red blue", count: min(32_768, AnyLanguageModel.SystemLanguageModel.default.contextSize * 3 / 10))
        let old = try await fixture.save(.user, "The folder code is \(marker). Archived paper colors:" + archive)
        let ack = try await fixture.save(.assistant, "Recorded this paper inventory:" + archive)
        let checkpoint = try await fixture.save(.assistant, "The folder code is \(marker).", kind: .summaryCheckpoint)
        let tail = try await fixture.save(.user, "Use a green folder.")
        let tailReply = try await fixture.save(.assistant, "I will use green.")
        let current = try await fixture.save(.user, "What is the folder code? Reply with the exact code only.")
        let model = AnyLanguageModel.SystemLanguageModel.default
        let full = SDKSession(model: model, transcript: .init(entries: [old, ack, tail, tailReply].map(sdkEntry)))
        do {
            let reply = try await full.respond(to: current.text, options: .init(temperature: 0, maximumResponseTokens: 64))
            return XCTFail("Expected actual overflow, got \(reply.content)")
        } catch {
            print("apple32 SDK overflow archiveBytes=\(old.text.utf8.count) type=\(String(reflecting: type(of: error))) error=\(String(reflecting: error)) localized=\(error.localizedDescription) entriesAfterError=\(full.transcript.count)")
            guard isContextOverflow(error) else { throw error }
        }
        // App-side reconstruction, not an SDK checkpoint facility. Reload all inputs from the isolated repo.
        let saved = try await fixture.rows()
        XCTAssertEqual(saved.map(\.id), [old, ack, checkpoint, tail, tailReply, current].map(\.id))
        let boundary = try XCTUnwrap(saved.lastIndex { $0.kind == .summaryCheckpoint })
        let retry = try XCTUnwrap(saved.last)
        let seed = saved[boundary..<saved.index(before: saved.endIndex)].map(sdkEntry)
        let rebuilt = SDKSession(model: model, transcript: .init(entries: seed))
        let answer = try await rebuilt.respond(to: retry.text, options: .init(temperature: 0, maximumResponseTokens: 64)).content
        XCTAssertTrue(answer.contains(marker))
        let next = "What color folder did we choose? Reply with just the color."
        let nextAnswer = try await rebuilt.respond(to: next, options: .init(temperature: 0, maximumResponseTokens: 64)).content
        XCTAssertTrue(nextAnswer.localizedCaseInsensitiveContains("green"))
        let transcript = rebuilt.transcript.map(sdkLine)
        let expected = ["instructions:" + checkpoint.text, "user:" + tail.text, "assistant:" + tailReply.text,
                        "user:" + current.text, "assistant:" + answer, "user:" + next, "assistant:" + nextAnswer]
        print("apple32 SDK app-side recovered savedIDs=\(saved.map(\.id)) transcript=\(transcript)")
        XCTAssertEqual(transcript, expected)
    }

    func testAppleFoundationRunnerReactiveOverflow() async throws {
        let fixture = try await SavedConversation()
        let store = ConversationRuntimeStore()
        let provider = ProviderSnapshot(id: UUID(), capability: .llm, kind: .apple, label: "Apple", baseURL: "")
        let state = SessionState(capability: .llm, provider: provider, phase: .connected)
        let capability = AppleFoundationLlmCapability(snapshot: provider, runtimeStore: store)
        let session = LlmSession(snapshot: provider, capability: capability, policy: SessionPolicy())
        let prompts = PromptOrchestrator(promptTemplates: .live(appName: "Valdis"))
        let config = PromptConfigResolverFactory.make(tokenCounter: .live(tokenizer: PromptTokenizer()))
        let runner = InferenceRunner(conversationRepo: fixture.storage.conversations, messageRepo: fixture.storage.messages,
            runtimeStore: store, eventEmitter: TestEventEmitter(), idGenerator: .live,
            inferenceSessions: .init(current: { _ in state }, withSession: { _, body in try await body(session, state) }),
            promptOrchestrator: prompts, promptConfigResolver: config, languageResolver: { "en" },
            statefulPromptAssembler: AppleStatefulPromptAssembler(runtimeStore: store, promptOrchestrator: prompts,
                                                               promptConfigResolver: config, languageResolver: { "en" }))
        // Cold resume: no live context to proactively compact. Each half fits alone; together they overflow.
        let window = AnyLanguageModel.SystemLanguageModel.default.contextSize
        let filler = String(repeating: " red blue", count: min(32_768, window * 3 / 10))
        let initial = try await fixture.save(.assistant, "Earlier project: green folder. Archive color inventory:" + filler, kind: .summaryCheckpoint)
        let tail = try await fixture.save(.user, "Keep the green folder on shelf seven.")
        let ack = try await fixture.save(.assistant, "The green folder is on shelf seven.")
        let current = try await fixture.save(.user, "New color inventory:" + filler + ". Reply with only the shelf number of the green folder.")
        let history = try await fixture.rows()
        // Let the assembler seed the short tail, rather than dropping it against its conservative input budget.
        let request = InferenceRequest(session: state, conversationId: fixture.id, model: ProviderDefaults.LLM.Apple.defaultModelID,
            params: LLMParams(temperature: 0, maxPromptTokens: 4 * window, maxOutputTokens: 128), responseID: UUID(),
            replyToMessageID: current.id, history: history, languageCode: "en")
        print("apple32 runner cold resume window=\(window) checkpointBytes=\(initial.text.utf8.count) currentBytes=\(current.text.utf8.count)")
        var answer: String?, failure: String?
        for await event in try await runner.runEvents(request) {
            switch event {
            case let .completed(message, _): answer = message.text
            case let .failed(payload): failure = String(describing: payload.error)
            case .cancelled: failure = "cancelled"
            default: break
            }
        }
        let rows = try await fixture.rows()
        let newCheckpoints = rows.filter { $0.kind == .summaryCheckpoint && $0.id != initial.id }
        let box = await AppleFoundationLlmCapability.getConversationSessionBox(runtimeStore: store, conversationID: fixture.id)
        let context = box.map { AppleTranscriptUtils().extract(transcript: $0.session.transcript, dropLastUser: false) }
        print("apple32 runner terminal=\(String(describing: answer)) failure=\(String(describing: failure)) newCheckpoints=\(newCheckpoints.map(\.text)) nativeHistory=\(context?.history.map { "\($0.role):\($0.content.utf8.count) bytes" } ?? [])")
        XCTAssertEqual(rows.filter { $0.kind == .chat && $0.role == .user }.map(\.id), [tail.id, current.id])
        XCTAssertEqual(newCheckpoints.count, 1)
        let generated = try XCTUnwrap(newCheckpoints.first?.text)
        XCTAssertTrue(context?.instructions.contains(generated) == true)
        let final = try XCTUnwrap(answer, "Recovery terminal: \(failure ?? "none")")
        let actual = try XCTUnwrap(context?.history)
        let expected = [PromptChunk(role: .user, content: tail.text), PromptChunk(role: .assistant, content: ack.text),
                        PromptChunk(role: .user, content: current.text), PromptChunk(role: .assistant, content: final)]
        XCTAssertTrue(actual == expected, "Recovered transcript must contain the full ordered tail and exactly one retry")
        XCTAssertTrue(final.contains("7") || final.localizedCaseInsensitiveContains("seven"))
    }
}

private enum ProbeFailure: Error { case unavailable, noPending }

private actor SavedConversation {
    let storage: Storage
    let id = UUID()
    private var seq = 0

    init() async throws {
        storage = try Storage.makeInMemoryTestStorage()
        try await storage.conversations.create(id: id, createdAt: Date(), state: .idle)
    }

    func save(_ role: MessageRole, _ text: String, kind: MessageKind = .chat) async throws -> MessageSnapshot {
        seq += 1
        let row = MessageSnapshot(id: UUID(), conversationId: id, seq: seq, role: role, kind: kind, text: text,
                                  createdAt: Date(), updatedAt: Date())
        try await storage.messages.insert(row)
        return row
    }

    func rows() async throws -> [MessageSnapshot] { try await storage.messages.orderedMessages(conversationId: id) }
}

private func sdkEntry(_ row: MessageSnapshot) -> SDKTranscript.Entry {
    let segments: [SDKTranscript.Segment] = [.text(.init(content: row.text))]
    if row.kind == .summaryCheckpoint { return .instructions(.init(id: row.id.uuidString, segments: segments, toolDefinitions: [])) }
    if row.role == .user { return .prompt(.init(id: row.id.uuidString, segments: segments)) }
    return .response(.init(id: row.id.uuidString, assetIDs: [], segments: segments))
}

private func sdkLine(_ entry: SDKTranscript.Entry) -> String {
    func text(_ segments: [SDKTranscript.Segment]) -> String {
        segments.map { if case let .text(segment) = $0 { segment.content } else { "<non-text>" } }.joined()
    }
    switch entry {
    case let .instructions(value): return "instructions:" + text(value.segments)
    case let .prompt(value): return "user:" + text(value.segments)
    case let .response(value): return "assistant:" + text(value.segments)
    default: return "<unexpected entry>"
    }
}

@available(macOS 26, *)
private func isContextOverflow(_ error: Error) -> Bool {
    if let error = error as? SDKSession.GenerationError, case .exceededContextWindowSize = error { return true }
    if let error = error as? FoundationModels.LanguageModelSession.GenerationError, case .exceededContextWindowSize = error { return true }
    #if compiler(>=6.4)
    if #available(macOS 27, *), let error = error as? FoundationModels.LanguageModelError, case .contextSizeExceeded = error { return true }
    #endif
    return false
}
#endif
