import Foundation
import HTTPTypes
import Logging
import XCTest
@testable import Valdis

extension LocalMessageFacetTests {
    func testStopDuringToolDiscoveryCannotStartOldHTTPOrCancelReplacement() async throws {
        let transport = AnyLanguageModelFixtureTransport(responses: [AnyLanguageModelFixtureAPI.completions.finalResponse])
        let provider = makeProviderSnapshot(kind: .http, baseURL: "https://fixture.invalid/v1")
        let state = makeSessionState(provider: provider), store = ConversationRuntimeStore()
        let capability = HttpLlmCapability(configuration: try .init(apiType: .completions, baseURL: provider.baseURL), transport: transport, runtimeStore: store)
        let session = LlmSession(snapshot: provider, capability: capability, policy: .init())
        let storage = try Storage.makeInMemoryTestStorage(), emitter = TestEventEmitter()
        let context = StatelessPromptContext(
            promptOrchestrator: .testValue, promptConfigResolver: { _, _ in .init(maxPromptTokens: 32768, tokenizer: .init { _ in 1 }) },
            languageResolver: { "en" }, defaultSummarizer: nil, conversationRepo: storage.conversations, messageRepo: storage.messages,
            eventEmitter: emitter, idGenerator: .live, dateProvider: .live, logger: .init(label: "Tests.HttpTurn")
        )
        let enteredA = expectation(description: "A preparing"), enteredB = expectation(description: "B preparing")
        let gates = LockedValue<[CheckedContinuation<Void, Never>]>([])
        let runner = InferenceRunnerStub()
        let facet = LocalMessageFacet(
            conversationRepo: storage.conversations, messageRepo: storage.messages, inferenceRunner: runner,
            promptContext: context, eventEmitter: emitter, runtimeStore: store, dateProvider: .live,
            inferenceSessions: .init(withSession: { _, body in try await body(session, state) }),
            toolCatalog: .init(snapshot: { _, _ in
                await withCheckedContinuation { resume in
                    let first = gates.withValue { $0.append(resume); return $0.count == 1 }
                    (first ? enteredA : enteredB).fulfill()
                }
                return []
            }, observeChanges: { AsyncStream { $0.finish() } })
        )
        let conversation = UUID(), responseB = UUID()
        let a = Task<Void, Error> { () async throws -> Void in
            try await facet.submit(.init(conversationID: conversation, items: [.init(text: "old", id: UUID())], model: "fixture", params: nil, source: .ui))
        }
        await fulfillment(of: [enteredA], timeout: 5)
        await facet.cancelActiveInference(conversationId: conversation)
        let b = Task<Void, Error> { () async throws -> Void in
            try await facet.submit(.init(conversationID: conversation, items: [.init(text: "current", id: UUID())], model: "fixture", params: nil, source: .ui, responseID: responseB))
        }
        await fulfillment(of: [enteredB], timeout: 5)
        let waiting = gates.get()
        XCTAssertEqual(waiting.count, 2)
        guard waiting.count == 2 else { waiting.forEach { $0.resume() }; return }
        waiting[0].resume()
        try await a.value
        let owner = await store.activeResponseID(for: conversation)
        XCTAssertEqual(owner, responseB)
        XCTAssertTrue(transport.requests.isEmpty)
        waiting[1].resume()
        try await b.value
        let messages = try await storage.messages.orderedMessages(conversationId: conversation)
        XCTAssertEqual(messages.filter { $0.role == .assistant }.map(\.text), ["Paris is warmer."])
        XCTAssertEqual(transport.requests.count, 1)
        let runnerRequests = await runner.recordedRequests()
        XCTAssertTrue(runnerRequests.isEmpty)
    }

    func testReplacementWaitsForPendingTerminalPublicationBeforeStreaming() async throws {
        try await exerciseQueuedReplacement(deleteConversation: false)
    }

    func testDeletionDrainsPublicationAndDiscardsQueuedReplacement() async throws {
        try await exerciseQueuedReplacement(deleteConversation: true)
    }

    private func exerciseQueuedReplacement(deleteConversation: Bool) async throws {
        let final = AnyLanguageModelFixtureAPI.completions.finalResponse
        let transport = AnyLanguageModelFixtureTransport(responses: [final, final.replacingOccurrences(of: "Paris is warmer.", with: "Second answer")])
        let provider = makeProviderSnapshot(kind: .http), state = makeSessionState(provider: provider)
        let store = ConversationRuntimeStore(), storage = try Storage.makeInMemoryTestStorage()
        let http = HttpLlmCapability(configuration: try .init(apiType: .completions, baseURL: provider.baseURL), transport: transport, runtimeStore: store)
        let session = LlmSession(snapshot: provider, capability: http, policy: .init())
        let publishing = expectation(description: "A saved its answer; publication is suspended")
        let release = AsyncStream<Void>.makeStream()
        let emitter = TestEventEmitter { dto in
            if dto.text == "Paris is warmer." {
                publishing.fulfill()
                var gate = release.stream.makeAsyncIterator()
                _ = await gate.next()
            }
        }
        let prompt = StatelessPromptContext(promptOrchestrator: .testValue, promptConfigResolver: { _, _ in nil }, languageResolver: { "en" }, defaultSummarizer: nil,
                                            conversationRepo: storage.conversations, messageRepo: storage.messages, eventEmitter: emitter, idGenerator: .live, dateProvider: .live, logger: .init(label: "Tests.HttpTurn"))
        let secondEntered = expectation(description: "B acquired the same session"), acquisitions = LockedValue(0)
        let facet = LocalMessageFacet(conversationRepo: storage.conversations, messageRepo: storage.messages, inferenceRunner: InferenceRunnerStub(),
                                      promptContext: prompt, eventEmitter: emitter, runtimeStore: store, dateProvider: .live,
                                      inferenceSessions: .init(withSession: { _, body in
                                          if acquisitions.withValue({ $0 += 1; return $0 }) == 2 { secondEntered.fulfill() }
                                          try await body(session, state)
                                      }), toolCatalog: .init(snapshot: { _, _ in [] }, observeChanges: { AsyncStream { $0.finish() } }))
        let request = LocalMessageRequest(conversationID: UUID(), items: [.init(text: "First question", id: UUID())], model: "fixture", params: nil, source: .ui)
        let first = Task<Void, Error> { () async throws -> Void in try await facet.submit(request) }
        await fulfillment(of: [publishing], timeout: 5)
        let second = Task<Void, Error> { () async throws -> Void in try await facet.startResponse(request) }
        await fulfillment(of: [secondEntered], timeout: 5)
        let startedTooSoon = await waitUntil(timeout: 0.2) { transport.requests.count > 1 }
        XCTAssertFalse(startedTooSoon)
        if deleteConversation {
            let client = StorageClient.live(storage: storage)
            let conversations = ConversationsClient.live(storageClient: client)
            let clearing = expectation(description: "Deletion entered the turn owner")
            let deletion = LocalConversationsFacet(conversations: conversations, conversationDeletion: .live(conversations: conversations, messages: .live(
                messages: .live(repo: storage.messages), attachments: .live(storageAttachments: client.attachments))), eventEmitter: emitter,
                withConversationDeletion: { id, delete in
                    clearing.fulfill()
                    try await facet.withConversationDeletion(id, delete: delete)
                }, dateProvider: .live)
            let finished = LockedValue(false)
            let remove = Task<Void, Error> {
                try await deletion.deleteConversation(id: request.conversationID)
                finished.withValue { $0 = true }
            }
            await fulfillment(of: [clearing], timeout: 5)
            let deletedBeforePublication = await waitUntil(timeout: 0.2) { finished.get() }
            release.continuation.finish()
            try await remove.value
            try await first.value
            try await second.value
            let messages = try await storage.messages.orderedMessages(conversationId: request.conversationID)
            XCTAssertFalse(deletedBeforePublication)
            XCTAssertTrue(messages.isEmpty)
            XCTAssertEqual(transport.requests.count, 1)
            return
        }
        release.continuation.finish()
        try await first.value
        try await second.value
        let states = await emitter.stateChanges.map(\.state)
        XCTAssertEqual(states.suffix(4), [.streaming, .idle, .streaming, .idle])
        XCTAssertEqual(transport.requests.count, 2)
    }

    func testSubmitDuringDeletionDoesNotPersistInputAndCanRetryAfterDeletionFails() async throws {
        let storage = try Storage.makeInMemoryTestStorage(), id = UUID()
        let facet = LocalMessageFacet(conversationRepo: storage.conversations, messageRepo: storage.messages,
                                      inferenceRunner: InferenceRunnerStub(), eventEmitter: TestEventEmitter(),
                                      runtimeStore: ConversationRuntimeStore(), dateProvider: .live)
        try await storage.conversations.create(id: id, createdAt: Date(), state: .streaming)
        let deleting = expectation(description: "Удаление дошло до хранилища")
        let release = AsyncStream<Void>.makeStream()
        defer { release.continuation.finish() }
        let deletion = Task<Void, Error> { () async throws -> Void in
            try await facet.withConversationDeletion(id) {
                deleting.fulfill()
                var gate = release.stream.makeAsyncIterator()
                _ = await gate.next()
                throw AppError(code: .storage(.conversationDeleteFailed))
            }
        }
        await fulfillment(of: [deleting], timeout: 3)
        let messageID = UUID()
        let request = LocalMessageRequest(conversationID: id, items: [.init(text: "Retry me", id: messageID)], model: "fixture", params: nil, source: .ui)
        do {
            try await facet.submit(request)
            XCTFail("Удаляемый разговор принял новый ввод")
        } catch let error as AppError { XCTAssertEqual(error.code, .inference(.conversationBeingDeleted)) }
        let rejected = try await storage.messages.getSnapshot(messageID)
        XCTAssertNil(rejected)

        release.continuation.finish()
        do {
            try await deletion.value
            XCTFail("Ошибка удаления не дошла до клиента")
        } catch let error as AppError { XCTAssertEqual(error.code, .storage(.conversationDeleteFailed)) }
        let snapshot = try await storage.conversations.snapshot(id)
        XCTAssertEqual(snapshot?.state, .streaming, "Состояние разговора должно сохраниться, если удаление не отменило ход")
        try await facet.submit(request)
        let retried = try await storage.messages.getSnapshot(messageID)
        XCTAssertEqual(retried?.text, "Retry me")
    }

    func testNextHttpPromptReadsHistoryAfterPredecessorSaves() async throws {
        let final = AnyLanguageModelFixtureAPI.completions.finalResponse, priorAnswer = "Answer from A"
        let transport = AnyLanguageModelFixtureTransport(responses: [final.replacingOccurrences(of: "Paris is warmer.", with: priorAnswer), final])
        let provider = makeProviderSnapshot(kind: .http), state = makeSessionState(provider: provider), runtime = ConversationRuntimeStore()
        let http = HttpLlmCapability(configuration: try .init(apiType: .completions, baseURL: provider.baseURL), transport: transport, runtimeStore: runtime)
        let session = LlmSession(snapshot: provider, capability: http, policy: .init()), storage = try Storage.makeInMemoryTestStorage()
        let emitter = TestEventEmitter(), conversation = UUID(), responseA = UUID()
        let publishing = expectation(description: "Финал A принят, но ещё не записан"), bEntered = expectation(description: "B получил сессию")
        let release = AsyncStream<Void>.makeStream()
        defer { release.continuation.finish() }
        let prompt = StatelessPromptContext(promptOrchestrator: .testValue, promptConfigResolver: { _, _ in nil }, languageResolver: { "en" }, defaultSummarizer: nil,
                                            conversationRepo: storage.conversations, messageRepo: storage.messages, eventEmitter: emitter, idGenerator: .live, dateProvider: .live, logger: .init(label: "Tests.HttpTurn"))
        let facet = LocalMessageFacet(conversationRepo: storage.conversations, messageRepo: storage.messages, inferenceRunner: InferenceRunnerStub(),
                                     promptContext: prompt, eventEmitter: emitter, runtimeStore: runtime, dateProvider: .live,
                                     inferenceSessions: .init(withSession: { _, body in bEntered.fulfill(); try await body(session, state) }),
                                     toolCatalog: .init(snapshot: { _, _ in [] }, observeChanges: { AsyncStream { $0.finish() } }))
        try await facet.ingest(.init(conversationID: conversation, items: [.init(text: "First question", id: UUID())], params: nil, source: .ui))
        let first = Task<Void, Error> { () async throws -> Void in
            let input = LlmInferenceRequest(conversationID: conversation, responseID: responseA, requestID: UUID(), replyToMessageID: nil,
                                            modelID: "fixture", promptEnvelope: .init(mode: .text, language: .appPreferred, history: [.init(role: .user, content: "First question")]))
            try await session.runHttpTurn(conversationID: conversation, responseID: responseA) { capability, _ in
                try await capability.complete(input, executeTool: nil)
            } finish: { event in
                guard let event else { return XCTFail("A потерял финал до публикации") }
                publishing.fulfill()
                var gate = release.stream.makeAsyncIterator()
                _ = await gate.next()
                await facet.inferenceEventHandler.handle(event: event, request: .init(session: state, conversationId: conversation, model: "fixture", params: nil), responseId: responseA)
            }
        }
        await fulfillment(of: [publishing], timeout: 3)
        let now = Date()
        try await storage.messages.upsert(.init(id: UUID(), conversationId: conversation, seq: MessageTimelineSequence.user.rawValue, role: .user, text: "Follow-up", createdAt: now, updatedAt: now))
        let second = Task<Void, Error> { () async throws -> Void in
            try await facet.startResponse(.init(conversationID: conversation, items: [], model: "fixture", params: nil, source: .ui))
        }
        await fulfillment(of: [bEntered], timeout: 3)
        release.continuation.finish()
        try await first.value
        try await second.value
        let history = try await storage.messages.orderedMessages(conversationId: conversation)
        XCTAssertEqual(history.filter { $0.role == .assistant }.map(\.text), [priorAnswer, "Paris is warmer."])
        XCTAssertEqual(transport.requests.count, 2)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(transport.requests.last?.body)) as? [String: Any])
        let messages = try XCTUnwrap(body["messages"] as? [[String: Any]])
        let assistant = messages.filter { $0["role"] as? String == "assistant" }
        let text = assistant.flatMap { row -> [String] in
            if let content = row["content"] as? String { return [content] }
            return (row["content"] as? [[String: Any]])?.compactMap { $0["text"] as? String } ?? []
        }
        XCTAssertEqual(text, [priorAnswer], "POST хода B должен содержать сохранённый финал A")
    }

    func testEditDuringFinalPublicationExcludesOldAnswerFromNextPrompt() async throws {
        let oldAnswer = "Answer to the original question", revisedQuestion = "Revised question"
        let final = AnyLanguageModelFixtureAPI.completions.finalResponse
        let transport = AnyLanguageModelFixtureTransport(responses: [final.replacingOccurrences(of: "Paris is warmer.", with: oldAnswer), final])
        let storage = try Storage.makeInMemoryTestStorage(), emitter = TestEventEmitter(), runtime = ConversationRuntimeStore()
        let provider = makeProviderSnapshot(kind: .http), state = makeSessionState(provider: provider)
        let http = HttpLlmCapability(configuration: try .init(apiType: .completions, baseURL: provider.baseURL), transport: transport, runtimeStore: runtime)
        let session = LlmSession(snapshot: provider, capability: http, policy: .init())
        let publishing = expectation(description: "Принят финал A, запись ещё не начата")
        let release = AsyncStream<Void>.makeStream()
        defer { release.continuation.finish() }
        let handler = GatedCompletionHandler(base: .init(conversationRepo: storage.conversations, messageRepo: storage.messages, eventEmitter: emitter,
                                                         logger: .init(label: "Tests.EditDuringPublication"), titleGenerator: nil), beforeSave: { event in
            guard event.text == oldAnswer else { return }
            publishing.fulfill()
            var gate = release.stream.makeAsyncIterator()
            _ = await gate.next()
        })
        let prompt = StatelessPromptContext(promptOrchestrator: .testValue, promptConfigResolver: { _, _ in nil }, languageResolver: { "en" }, defaultSummarizer: nil,
                                            conversationRepo: storage.conversations, messageRepo: storage.messages, eventEmitter: emitter, idGenerator: .live, dateProvider: .live, logger: .init(label: "Tests.HttpTurn"))
        let facet = LocalMessageFacet(conversationRepo: storage.conversations, messageRepo: storage.messages, inferenceRunner: InferenceRunnerStub(),
                                      inferenceEventHandler: handler, promptContext: prompt, eventEmitter: emitter, runtimeStore: runtime, dateProvider: .live,
                                      inferenceSessions: .init(withSession: { _, body in try await body(session, state) }),
                                      toolCatalog: .init(snapshot: { _, _ in [] }, observeChanges: { AsyncStream { $0.finish() } }))
        let conversation = UUID(), question = UUID()
        let first = Task<Void, Error> { () async throws -> Void in
            try await facet.submit(.init(conversationID: conversation, items: [.init(text: "Original question", id: question)], model: "fixture", params: nil, source: .ui))
        }
        await fulfillment(of: [publishing], timeout: 3)
        let editing = expectation(description: "Отправлена правка исходного вопроса"), edited = LockedValue(false)
        let edit = Task<Void, Error> { () async throws -> Void in
            editing.fulfill()
            try await facet.edit(.init(conversationID: conversation, messageID: question, text: revisedQuestion))
            edited.withValue { $0 = true }
        }
        await fulfillment(of: [editing], timeout: 3)
        // Если edit корректно ждёт запись, освобождаем публикацию по таймауту. Проверяем данные, а не длительность ожидания.
        _ = await waitUntil(timeout: 0.5) { edited.get() }
        release.continuation.finish()
        try await first.value
        try await edit.value
        let history = try await storage.messages.orderedMessages(conversationId: conversation)
        XCTAssertEqual(history.map(\.text), [revisedQuestion])
        let syncHistory = try await storage.messages.historySnapshots(conversationId: conversation)
        XCTAssertEqual(syncHistory.filter { $0.role == .assistant && $0.isDeleted }.map(\.text), [oldAnswer],
                       "Клиент синхронизации должен получить удаление уже опубликованного ответа")
        try await facet.startResponse(.init(conversationID: conversation, items: [], model: "fixture", params: nil, source: .ui))
        XCTAssertEqual(transport.requests.count, 2)
        let body = String(decoding: try XCTUnwrap(transport.requests.last?.body), as: UTF8.self)
        XCTAssertTrue(body.contains(revisedQuestion))
        XCTAssertFalse(body.contains(oldAnswer), "POST после правки содержит ответ на исходный вопрос")
    }

    func testCompletionsToolCallsWithoutCallsCannotSaveAnswer() async throws {
        for calls in ["", #", "tool_calls": []"#] {
            let response = #"{"id":"chat_1","choices":[{"index":0,"finish_reason":"tool_calls","message":{"role":"assistant","content":"Checking both cities."\#(calls)}}]}"#
            try await assertEmptyToolRoundFails(.completions, response: response)
        }
    }

    func testAnthropicToolUseWithoutCallsCannotSaveAnswer() async throws {
        for content in [#""content":[{"type":"text","text":"Checking both cities."}],"#, #""content":[],"#, ""] {
            let response = #"{"id":"msg_1","type":"message","role":"assistant","model":"fixture-model",\#(content)"stop_reason":"tool_use","usage":{"input_tokens":10,"output_tokens":5}}"#
            try await assertEmptyToolRoundFails(.anthropic, response: response)
        }
    }

    private func assertEmptyToolRoundFails(_ apiType: LlmAPIType, response: String) async throws {
        let transport = AnyLanguageModelFixtureTransport(responses: [response])
        let provider = makeProviderSnapshot(kind: .http, baseURL: "https://fixture.invalid/v1")
        let runtime = ConversationRuntimeStore(), state = makeSessionState(provider: provider)
        let http = HttpLlmCapability(configuration: try .init(apiType: apiType, baseURL: provider.baseURL), transport: transport, runtimeStore: runtime)
        let session = LlmSession(snapshot: provider, capability: http, policy: .init())
        let storage = try Storage.makeInMemoryTestStorage(), emitter = TestEventEmitter()
        let prompt = StatelessPromptContext(promptOrchestrator: .testValue, promptConfigResolver: { _, _ in nil }, languageResolver: { "en" }, defaultSummarizer: nil,
                                            conversationRepo: storage.conversations, messageRepo: storage.messages, eventEmitter: emitter, idGenerator: .live, dateProvider: .live, logger: .init(label: "Tests.HttpTurn"))
        let tool = ToolDefinitionDTO(id: "weather", name: "get_weather", display_name: "Weather", description: "Get city weather",
                                     input_schema: .object(["type": .string("object"), "properties": .object([:])]), enabled: true)
        let executions = LockedValue(0)
        let executor = ToolExecutorClient { call in
            executions.withValue { $0 += 1 }
            return .success(.init(toolCallID: call.toolCallID, toolName: call.toolName, output: .string("done")))
        }
        let facet = LocalMessageFacet(conversationRepo: storage.conversations, messageRepo: storage.messages, inferenceRunner: InferenceRunnerStub(),
                                      promptContext: prompt, toolExecution: .init(executor: executor, broker: nil, tracker: nil),
                                      eventEmitter: emitter, runtimeStore: runtime, dateProvider: .live,
                                      inferenceSessions: .init(withSession: { _, body in try await body(session, state) }),
                                      toolCatalog: .init(snapshot: { _, _ in [tool] }, observeChanges: { AsyncStream { $0.finish() } }))
        let id = UUID()
        try await facet.submit(.init(conversationID: id, items: [.init(text: "Compare both cities.", id: UUID())], model: "fixture-model", params: nil, source: .ui))

        let snapshot = try await storage.conversations.snapshot(id)
        let messages = try await storage.messages.orderedMessages(conversationId: id)
        XCTAssertEqual(snapshot?.lastAppErrorCode, .provider(.invalidResponse), response)
        XCTAssertEqual(messages.filter { $0.role == .assistant }.map(\.text), [], response)
        XCTAssertEqual(executions.get(), 0, response)
        XCTAssertEqual(transport.requests.map(\.http.method), [.post], response)
    }

    func testSkipClearsActiveLocalToolAndSendsItsNeutralOutputToHttpProvider() async throws {
        let tool = CurrentDateTimeTool.definition(enabled: true)
        let call = #"{"id":"chat_1","choices":[{"index":0,"finish_reason":"tool_calls","message":{"role":"assistant","tool_calls":[{"id":"date_1","type":"function","function":{"name":"\#(tool.name)","arguments":"{}"}}]}}]}"#
        let started = expectation(description: "Локальный инструмент начал выполнение")
        let cancelled = LockedValue(false)
        let turn = try HttpToolTurn(call: call, tool: tool, executor: .init { _ in
            started.fulfill()
            defer { cancelled.set(Task.isCancelled) }
            try await Task.sleep(for: .seconds(10))
            return .failure(AppError(code: .inference(.toolExecutionTimedOut)))
        })
        let task = Task<Void, Error> { () async throws -> Void in try await turn.submit() }
        defer { task.cancel() }
        await fulfillment(of: [started], timeout: 5)
        let active = await turn.tracker.snapshot(conversationID: turn.id)
        XCTAssertEqual(active.map(\.toolName), [tool.name])
        XCTAssertEqual(active.map(\.displayName), [tool.display_name])
        let visible = await turn.facet.inferenceEventHandler.ephemeralStateStore.snapshot(responseID: turn.responseID)
        XCTAssertEqual(visible?.activeToolCall?.toolCallID, try XCTUnwrap(active.first).id)
        let skipped = await turn.runtime.requestToolSkip(conversationId: turn.id, responseID: turn.responseID)
        XCTAssertTrue(skipped)
        try await task.value

        let remaining = await turn.tracker.snapshot(conversationID: turn.id)
        XCTAssertTrue(cancelled.get())
        XCTAssertTrue(remaining.isEmpty)
        let outputs = try turn.toolOutputs()
        XCTAssertEqual(outputs.compactMap { $0["tool_call_id"] as? String }, ["date_1"])
        XCTAssertEqual(outputs.compactMap { $0["content"] as? String }, [""])
        let messages = try await turn.storage.messages.orderedMessages(conversationId: turn.id)
        XCTAssertEqual(messages.filter { $0.role == .assistant }.map(\.text), ["Paris is warmer."])
    }

    func testNearbyPlacesFailureBecomesRecoverableOutputInHttpTurn() async throws {
        let api = AnyLanguageModelFixtureAPI.completions
        let tool = NearbyPlacesTool.definition(enabled: true)
        let call = api.secondToolRound.replacingOccurrences(of: "get_weather", with: tool.name).replacingOccurrences(of: "city", with: "query")
        let error = AppError(code: .location(.networkUnavailable))
        let turn = try HttpToolTurn(call: call, tool: tool, executor: .init { _ in .failure(error) })
        try await turn.submit()

        let outputs = try turn.toolOutputs()
        XCTAssertEqual(outputs.compactMap { $0["tool_call_id"] as? String }, ["call_3"])
        let content = try XCTUnwrap(outputs.first?["content"] as? String)
        XCTAssertEqual(try JSONValue(data: Data(content.utf8)), .object([
            "status": .string("error"), "error": .object(["code": .string(error.code.stableCode), "message": .string(error.userFacingMessage)])
        ]))
        let messages = try await turn.storage.messages.orderedMessages(conversationId: turn.id)
        XCTAssertEqual(messages.filter { $0.role == .assistant }.map(\.text), ["Paris is warmer."])
    }

    func testHttpSessionUsesSummaryImagesAndToolResultsThenRereadsEditedHistory() async throws {
        let api = AnyLanguageModelFixtureAPI.completions
        let summary = "The itinerary includes two cities."
        let transport = AnyLanguageModelFixtureTransport(responses: [
            api.finalResponse.replacingOccurrences(of: "Paris is warmer.", with: summary),
            api.toolCallsResponse, api.finalResponse, api.finalResponse
        ])
        let provider = makeProviderSnapshot(kind: .http, baseURL: "https://fixture.invalid/v1")
        let state = makeSessionState(provider: provider)
        let store = ConversationRuntimeStore()
        let capability = HttpLlmCapability(
            configuration: try .init(apiType: .completions, baseURL: provider.baseURL), transport: transport, runtimeStore: store,
            attachmentBinaryResolver: .init { ids in ids.map {
                .init(id: $0, kind: .image, mimeType: "image/png", fileURL: URL(fileURLWithPath: "/unused"), bytes: Data($0.uuidString.utf8))
            } }
        )
        let session = LlmSession(snapshot: provider, capability: capability, policy: .init())
        let storage = try Storage.makeInMemoryTestStorage()
        let emitter = TestEventEmitter()
        let runner = InferenceRunnerStub()
        let context = StatelessPromptContext(
            promptOrchestrator: .testValue, promptConfigResolver: { _, _ in
                .init(maxPromptTokens: 32_768, tokenizer: .init { $0 == "Earlier itinerary" ? ProviderDefaults.LLM.safeMinimumPromptTokens : 1 })
            }, languageResolver: { "en" }, defaultSummarizer: nil, conversationRepo: storage.conversations,
            messageRepo: storage.messages, eventEmitter: emitter, idGenerator: .live, dateProvider: .live, logger: .init(label: "Tests.HttpTurn")
        )
        let tool = ToolDefinitionDTO(id: "weather", name: "get_weather", display_name: "Weather", description: "Get city weather",
                                     input_schema: .object(["type": .string("object"), "properties": .object(["city": .object(["type": .string("string")])])]), enabled: true)
        let executor = ToolExecutorClient { call in
            .success(.init(toolCallID: call.toolCallID, toolName: call.toolName, output: .object(["forecast": call.arguments])))
        }
        let facet = LocalMessageFacet(
            conversationRepo: storage.conversations, messageRepo: storage.messages, inferenceRunner: runner,
            promptContext: context, toolExecution: .init(executor: executor, broker: nil, tracker: nil),
            eventEmitter: emitter, runtimeStore: store, dateProvider: .live,
            inferenceSessions: .init(withSession: { _, body in try await body(session, state) }),
            toolCatalog: .init(snapshot: { _, _ in [tool] }, observeChanges: { AsyncStream { $0.finish() } })
        )
        let conversationID = UUID(), itineraryID = UUID(), mapID = UUID(), photoID = UUID()
        let request = LocalMessageRequest(conversationID: conversationID, items: [
            .init(text: "Earlier itinerary", id: itineraryID),
            .init(text: "Earlier map", id: UUID(), attachmentIDs: [mapID]),
            .init(text: "Compare this photo", id: UUID(), attachmentIDs: [photoID])
        ], model: "fixture-model", params: nil, source: .ui, globalSystemPrompt: "Respond as a travel guide.")
        try await facet.submit(request)

        let messages = try await storage.messages.orderedMessages(conversationId: conversationID)
        XCTAssertEqual(messages.filter { $0.kind == .summaryCheckpoint }.map(\.text), [summary])
        XCTAssertEqual(messages.filter { $0.role == .assistant && $0.kind == .chat }.map(\.text), ["Checking both cities.Paris is warmer."])
        let bodies = try transport.requests.map { try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap($0.body)) as? [String: Any]) }
        XCTAssertEqual(bodies.count, 3)
        guard bodies.count == 3 else { return }
        let firstChat = try XCTUnwrap(bodies[1]["messages"] as? [[String: Any]])
        let instructionBlocks = try XCTUnwrap(firstChat.first?["content"] as? [[String: Any]])
        let instructions = instructionBlocks.compactMap { $0["text"] as? String }.joined(separator: "\n")
        XCTAssertEqual(firstChat.first?["role"] as? String, "system")
        XCTAssertTrue(instructions.contains(summary) && instructions.contains("Respond as a travel guide."))
        let users = firstChat.filter { $0["role"] as? String == "user" }
        XCTAssertEqual(users.count, 2)
        for (message, expected) in zip(users, [("Earlier map", mapID), ("Compare this photo", photoID)]) {
            let parts = try XCTUnwrap(message["content"] as? [[String: Any]])
            XCTAssertEqual(parts.compactMap { $0["text"] as? String }, [expected.0])
            XCTAssertEqual(parts.compactMap { ($0["image_url"] as? [String: String])?["url"] }, ["data:image/png;base64," + Data(expected.1.uuidString.utf8).base64EncodedString()])
        }
        let tools = try XCTUnwrap(bodies[1]["tools"] as? [[String: Any]])
        XCTAssertEqual(tools.compactMap { ($0["function"] as? [String: Any])?["name"] as? String }, [tool.name])
        let continuation = try XCTUnwrap(bodies[2]["messages"] as? [[String: Any]])
        let outputs = continuation.filter { $0["role"] as? String == "tool" }
        XCTAssertEqual(outputs.compactMap { $0["tool_call_id"] as? String }, ["call_1", "call_2"])
        for (message, city) in zip(outputs, ["Paris", "London"]) {
            let content = try XCTUnwrap(message["content"] as? String)
            XCTAssertEqual(try JSONValue(data: Data(content.utf8)), .object(["forecast": .object(["city": .string(city)])]))
        }

        try await facet.edit(.init(conversationID: conversationID, messageID: itineraryID, text: "Revised itinerary"))
        try await facet.startResponse(.init(conversationID: conversationID, items: [], model: "fixture-model", params: nil, source: .ui))
        XCTAssertEqual(transport.requests.count, 4)
        let revised = String(decoding: try XCTUnwrap(transport.requests.last?.body), as: UTF8.self)
        XCTAssertTrue(revised.contains("Revised itinerary"))
        for stale in [summary, "Earlier itinerary", "Compare this photo", "Paris is warmer.", "call_1"] { XCTAssertFalse(revised.contains(stale), stale) }
        let legacyRequests = await runner.recordedRequests()
        XCTAssertTrue(legacyRequests.isEmpty)
    }
}

@MainActor
private struct HttpToolTurn {
    let id = UUID(), responseID = UUID()
    let storage: Storage
    let runtime = ConversationRuntimeStore(), tracker = ToolExecutionStatusTracker()
    let transport: AnyLanguageModelFixtureTransport
    let facet: LocalMessageFacet

    init(call: String, tool: ToolDefinitionDTO, executor: ToolExecutorClient) throws {
        transport = AnyLanguageModelFixtureTransport(responses: [call, AnyLanguageModelFixtureAPI.completions.finalResponse])
        let provider = makeProviderSnapshot(kind: .http, baseURL: "https://fixture.invalid/v1"), state = makeSessionState(provider: provider)
        let http = HttpLlmCapability(configuration: try .init(apiType: .completions, baseURL: provider.baseURL), transport: transport, runtimeStore: runtime)
        let session = LlmSession(snapshot: provider, capability: http, policy: .init())
        storage = try Storage.makeInMemoryTestStorage()
        let emitter = TestEventEmitter()
        let prompt = StatelessPromptContext(promptOrchestrator: .testValue, promptConfigResolver: { _, _ in nil }, languageResolver: { "en" }, defaultSummarizer: nil,
                                            conversationRepo: storage.conversations, messageRepo: storage.messages, eventEmitter: emitter, idGenerator: .live, dateProvider: .live, logger: .init(label: "Tests.HttpTurn"))
        facet = LocalMessageFacet(conversationRepo: storage.conversations, messageRepo: storage.messages, inferenceRunner: InferenceRunnerStub(),
                                  promptContext: prompt, toolExecution: .init(executor: executor, broker: nil, tracker: tracker),
                                  eventEmitter: emitter, runtimeStore: runtime, dateProvider: .live,
                                  inferenceSessions: .init(withSession: { _, body in try await body(session, state) }),
                                  toolCatalog: .init(snapshot: { _, _ in [tool] }, observeChanges: { AsyncStream { $0.finish() } }))
    }

    func submit() async throws {
        try await facet.submit(.init(conversationID: id, items: [.init(text: "Compare both cities.", id: UUID())], model: "fixture-model", params: nil, source: .ui, responseID: responseID))
    }

    func toolOutputs() throws -> [[String: Any]] {
        XCTAssertEqual(transport.requests.count, 2)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(transport.requests.last?.body)) as? [String: Any])
        return try XCTUnwrap(body["messages"] as? [[String: Any]]).filter { $0["role"] as? String == "tool" }
    }
}

private struct GatedCompletionHandler: InferenceResponseLifecycleHandling {
    let base: InferenceResponseLifecycleHandler
    let beforeSave: @Sendable (ConversationItemAddedEvent) async -> Void
    var ephemeralStateStore: any InferenceResponseEphemeralStateStoring { base.ephemeralStateStore }

    func handle(event: InferenceEvent, request: InferenceRequest, responseId: UUID) async {
        if case let .completed(message, _) = event { await beforeSave(message) }
        await base.handle(event: event, request: request, responseId: responseId)
    }

    func consume(events: AsyncStream<InferenceEvent>, request: InferenceRequest, responseId: UUID) async {
        await base.consume(events: events, request: request, responseId: responseId)
    }
}
