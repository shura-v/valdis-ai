import FoundationModels
import XCTest
@testable import Valdis

@available(iOS 26, macOS 26, *)
final class AppleFoundationLlmCapabilityTests: XCTestCase {
    func testListModelsReflectsSystemAvailability() async throws {
        let runtimeStore = ConversationRuntimeStore()
        let capability = AppleFoundationLlmCapability(
            snapshot: ProviderSnapshot(
                id: UUID(),
                capability: .llm,
                kind: .apple,
                label: "Apple Foundation",
                baseURL: ""
            ),
            languageResolver: { "en" },
            dateProvider: { Date(timeIntervalSince1970: 0) },
            runtimeStore: runtimeStore
        )

        let request = LlmModelListRequest(requestID: UUID())

        switch SystemLanguageModel.default.availability {
        case .available:
            let models = try await capability.listModels(request)
            XCTAssertEqual(models.map(\.id), [ProviderDefaults.LLM.Apple.defaultModelID])
        case let .unavailable(reason):
            do {
                _ = try await capability.listModels(request)
                XCTFail("Expected capabilityUnavailable when availability is \(reason)")
            } catch let error as ProviderError {
                XCTAssertEqual(
                    error,
                    .capabilityUnavailable(ProviderDefaults.LLM.Apple.unavailableErrorMessage)
                )
            } catch {
                XCTFail("Unexpected error: \(error)")
            }
        }
    }

    func testSendTurnFailsWithEmptyPrompt() async throws {
        try requireAppleIntelligence()

        let fixedDate = Date(timeIntervalSince1970: 0)
        let snapshot = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .apple,
            label: "Apple Foundation",
            baseURL: ""
        )
        let capability = AppleFoundationLlmCapability(
            snapshot: snapshot,
            languageResolver: { "en" },
            dateProvider: { fixedDate },
            runtimeStore: ConversationRuntimeStore()
        )

        let conversationID = UUID()
        try await capability.ensureSession(
            conversationID: conversationID,
            instructions: ["instr"],
            history: [],
            tools: []
        )

        let responseID = UUID()
        let events = try await capability.sendTurnEvents(
            conversationID: conversationID,
            responseID: responseID,
            userText: "  "
        )
        let collected = await LlmResponseResult.collect(from: events)
        let result = try XCTUnwrap(collected)
        guard case let .failed(payload) = result else {
            XCTFail("Expected failed result, got \(result)")
            return
        }

        XCTAssertEqual(payload.conversationID, conversationID)
        XCTAssertEqual(payload.responseID, responseID)
        XCTAssertEqual(payload.error.message, "Empty prompt")
        XCTAssertEqual(
            payload.error.details,
            [
                "providerKind": snapshot.kind.rawValue,
                "connectionType": snapshot.connectionType.rawValue
            ]
        )
        XCTAssertEqual(payload.updatedAt, fixedDate)
    }

    func testSendTurnCompletes() async throws {
        try requireAppleIntelligence()

        let fixedDate = Date(timeIntervalSince1970: 0)
        let capability = AppleFoundationLlmCapability(
            snapshot: ProviderSnapshot(
                id: UUID(),
                capability: .llm,
                kind: .apple,
                label: "Apple Foundation",
                baseURL: ""
            ),
            languageResolver: { "en" },
            dateProvider: { fixedDate },
            runtimeStore: ConversationRuntimeStore()
        )

        let conversationID = UUID()
        try await capability.ensureSession(
            conversationID: conversationID,
            instructions: ["instr"],
            history: [],
            tools: []
        )

        let responseID = UUID()
        let events = try await capability.sendTurnEvents(
            conversationID: conversationID,
            responseID: responseID,
            userText: "Hi"
        )
        let collected = await LlmResponseResult.collect(from: events)
        let result = try XCTUnwrap(collected)
        guard case let .completed(_, completion) = result else {
            XCTFail("Expected completed result, got \(result)")
            return
        }

        XCTAssertEqual(completion.conversationID, conversationID)
        XCTAssertEqual(completion.responseID, responseID)
        XCTAssertEqual(completion.updatedAt, fixedDate)
    }

    func testCreateResponseEventsFinishesAfterCompletedEvent() async throws {
        try requireAppleIntelligence()

        let fixedDate = Date(timeIntervalSince1970: 0)
        let capability = AppleFoundationLlmCapability(
            snapshot: ProviderSnapshot(
                id: UUID(),
                capability: .llm,
                kind: .apple,
                label: "Apple Foundation",
                baseURL: ""
            ),
            languageResolver: { "en" },
            dateProvider: { fixedDate },
            runtimeStore: ConversationRuntimeStore()
        )

        let request = LlmInferenceRequest(
            conversationID: UUID(),
            responseID: UUID(),
            requestID: UUID(),
            replyToMessageID: nil,
            modelID: ProviderDefaults.LLM.Apple.defaultModelID,
            promptEnvelope: PromptEnvelope(
                mode: .title,
                language: .appPreferred,
                history: [PromptChunk(role: .user, content: "Name this chat")]
            ),
            promptMode: .title
        )

        let events = try await capability.createResponseEvents(request)
        let finished = expectation(description: "title response stream finished")
        let collectionTask = Task<[InferenceEvent], Never> {
            var collected: [InferenceEvent] = []
            for await event in events {
                collected.append(event)
            }
            finished.fulfill()
            return collected
        }

        await fulfillment(of: [finished], timeout: 2.0)
        let collected = await collectionTask.value

        guard case .completed = collected.first(where: { $0.isTerminal }) else {
            XCTFail("Expected terminal completed event, got \(collected)")
            return
        }
    }

    func testMakeTranscriptIncludesOnlyConfiguredNativeToolDefinitions() async throws {
        let capability = AppleFoundationLlmCapability(
            snapshot: ProviderSnapshot(
                id: UUID(),
                capability: .llm,
                kind: .apple,
                label: "Apple Foundation",
                baseURL: ""
            ),
            languageResolver: { "en" },
            dateProvider: { Date(timeIntervalSince1970: 0) },
            runtimeStore: ConversationRuntimeStore()
        )

        let transcript = await capability.makeTranscript(
            instructions: [],
            history: [PromptChunk(role: .user, content: "Hi")],
            tools: [ClientToolRegistry.nearbyPlaces.definition(enabled: true)]
        )

        guard let transcript else {
            return XCTFail("Expected transcript")
        }
        guard case let .instructions(entry) = transcript[0] else {
            return XCTFail("Expected synthesized instructions entry")
        }
        XCTAssertEqual(entry.toolDefinitions.map(\.name), [NearbyPlacesTool.name])
    }

    func testMakeNativeToolsReuseExecutorBackedEnabledTools() async throws {
        let capability = AppleFoundationLlmCapability(
            snapshot: ProviderSnapshot(
                id: UUID(),
                capability: .llm,
                kind: .apple,
                label: "Apple Foundation",
                baseURL: ""
            ),
            languageResolver: { "en" },
            dateProvider: { Date(timeIntervalSince1970: 0) },
            runtimeStore: ConversationRuntimeStore(),
            toolExecutor: .noop
        )

        let tools = try await capability.makeNativeTools(
            from: [
                ClientToolRegistry.currentDateTime.definition(enabled: true),
                ClientToolRegistry.nearbyPlaces.definition(enabled: true)
            ]
        )

        XCTAssertEqual(tools.map(\.name).sorted(), [CurrentDateTimeTool.name, NearbyPlacesTool.name].sorted())
    }

    func testMakeNativeToolsExcludesClientOwnedTools() async throws {
        let capability = AppleFoundationLlmCapability(
            snapshot: ProviderSnapshot(
                id: UUID(),
                capability: .llm,
                kind: .apple,
                label: "Apple Foundation",
                baseURL: ""
            ),
            languageResolver: { "en" },
            dateProvider: { Date(timeIntervalSince1970: 0) },
            runtimeStore: ConversationRuntimeStore(),
            toolExecutor: .noop
        )

        let tools = try await capability.makeNativeTools(
            from: [
                ClientToolRegistry.currentDateTime.definition(enabled: true),
                ClientToolRegistry.nearbyPlaces.definition(enabled: true)
            ],
            excludingClientTools: [
                ClientToolRegistry.nearbyPlaces.definition(enabled: true)
            ]
        )

        XCTAssertEqual(tools.map(\.name), [CurrentDateTimeTool.name])
    }

    func testSendTurnEventsFinishesAfterCompletedEvent() async throws {
        try requireAppleIntelligence()

        let fixedDate = Date(timeIntervalSince1970: 0)
        let capability = AppleFoundationLlmCapability(
            snapshot: ProviderSnapshot(
                id: UUID(),
                capability: .llm,
                kind: .apple,
                label: "Apple Foundation",
                baseURL: ""
            ),
            languageResolver: { "en" },
            dateProvider: { fixedDate },
            runtimeStore: ConversationRuntimeStore()
        )

        let conversationID = UUID()
        try await capability.ensureSession(
            conversationID: conversationID,
            instructions: ["instr"],
            history: [],
            tools: []
        )

        let events = try await capability.sendTurnEvents(
            conversationID: conversationID,
            responseID: UUID(),
            userText: "Hi"
        )
        let finished = expectation(description: "stateful response stream finished")
        let collectionTask = Task<[InferenceEvent], Never> {
            var collected: [InferenceEvent] = []
            for await event in events {
                collected.append(event)
            }
            finished.fulfill()
            return collected
        }

        await fulfillment(of: [finished], timeout: 2.0)
        let collected = await collectionTask.value

        guard case .completed = collected.first(where: { $0.isTerminal }) else {
            XCTFail("Expected terminal completed event, got \(collected)")
            return
        }
    }

    func testAppleInferenceErrorPayloadPreservesGenerationErrorMetadata() async throws {
        let capability = AppleFoundationLlmCapability(
            snapshot: ProviderSnapshot(
                id: UUID(),
                capability: .llm,
                kind: .apple,
                label: "Apple Foundation",
                baseURL: ""
            ),
            languageResolver: { "en" },
            dateProvider: { Date(timeIntervalSince1970: 0) },
            runtimeStore: ConversationRuntimeStore()
        )

        let error = LanguageModelSession.GenerationError.unsupportedLanguageOrLocale(
            .init(debugDescription: "Unsupported locale")
        )

        let payload = capability.makeAppleInferenceErrorPayload(
            for: error,
            fallbackDetails: [
                "providerKind": "apple",
                "connectionType": "local"
            ]
        )

        XCTAssertEqual(payload.message, "Unsupported locale")
        XCTAssertEqual(payload.details["error_type"], ConversationErrorType.unsupportedLanguage.rawValue)
        XCTAssertEqual(payload.details["app_error_code"], AppError.from(GenerationError.unsupportedLanguage).code.stableCode)
    }

    func testAppleInferenceErrorPayloadMarksOverflowDetails() async throws {
        let capability = AppleFoundationLlmCapability(
            snapshot: ProviderSnapshot(
                id: UUID(),
                capability: .llm,
                kind: .apple,
                label: "Apple Foundation",
                baseURL: ""
            ),
            languageResolver: { "en" },
            dateProvider: { Date(timeIntervalSince1970: 0) },
            runtimeStore: ConversationRuntimeStore()
        )

        let error = LanguageModelSession.GenerationError.exceededContextWindowSize(
            .init(debugDescription: "Too much context")
        )

        let payload = capability.makeAppleInferenceErrorPayload(
            for: error,
            fallbackDetails: [
                "providerKind": "apple",
                "connectionType": "local"
            ]
        )

        XCTAssertEqual(payload.details["error_type"], ConversationErrorType(from: LlmOverflowError.contextWindowExceeded).rawValue)
        XCTAssertEqual(payload.details["app_error_code"], AppError.from(LlmOverflowError.contextWindowExceeded).code.stableCode)
    }

    func testAppleInferenceErrorPayloadPreservesRawAppErrorMetadata() async throws {
        let capability = AppleFoundationLlmCapability(
            snapshot: ProviderSnapshot(
                id: UUID(),
                capability: .llm,
                kind: .apple,
                label: "Apple Foundation",
                baseURL: ""
            ),
            languageResolver: { "en" },
            dateProvider: { Date(timeIntervalSince1970: 0) },
            runtimeStore: ConversationRuntimeStore()
        )

        let error = AppError(
            code: .inference(.toolExecutionInvalidInput),
            context: .realtimeWebSocket,
            details: AppErrorDetails([
                "tool_name": NearbyPlacesTool.name,
                "tool_call_id": "call_123",
                "reason": "Missing required argument 'query'."
            ]),
            underlying: nil
        )

        let payload = capability.makeAppleInferenceErrorPayload(
            for: error,
            fallbackDetails: [
                "providerKind": "apple",
                "connectionType": "local"
            ]
        )

        XCTAssertEqual(payload.message, error.userFacingMessage)
        XCTAssertEqual(payload.details["app_error_code"], AppErrorCode.inference(.toolExecutionInvalidInput).stableCode)
        XCTAssertEqual(payload.details["app_error_context"], AppErrorContext.realtimeWebSocket.rawValue)
        XCTAssertEqual(payload.details["tool_name"], NearbyPlacesTool.name)
        XCTAssertEqual(payload.details["tool_call_id"], "call_123")
        XCTAssertEqual(payload.details["reason"], "Missing required argument 'query'.")
    }

    func testYieldPreservesAppleToolCallMetadata() async throws {
        let capability = AppleFoundationLlmCapability(
            snapshot: ProviderSnapshot(
                id: UUID(),
                capability: .llm,
                kind: .apple,
                label: "Apple Foundation",
                baseURL: ""
            ),
            languageResolver: { "en" },
            dateProvider: { Date(timeIntervalSince1970: 0) },
            runtimeStore: ConversationRuntimeStore()
        )

        let request = LlmInferenceRequest(
            conversationID: UUID(),
            responseID: UUID(),
            requestID: UUID(),
            replyToMessageID: nil,
            modelID: ProviderDefaults.LLM.Apple.defaultModelID
        )
        let pair = AsyncStream<InferenceEvent>.makeStream()
        await capability.yield(
            continuation: pair.continuation,
            request: request,
            event: .toolCall(
                .init(
                    toolCallID: UUID(),
                    providerToolCallID: "apple-tool-1",
                    toolName: NearbyPlacesTool.name,
                    arguments: .object(["city": .string("Moscow")]),
                    phase: .started
                )
            )
        )
        pair.continuation.finish()

        let events = await collect(pair.stream)
        guard case let .toolCall(payload) = try XCTUnwrap(events.first) else {
            return XCTFail("Expected toolCall event")
        }
        XCTAssertEqual(payload.providerToolCallID, "apple-tool-1")
        XCTAssertEqual(payload.arguments, .object(["city": .string("Moscow")]))
    }

    func testEnsureSessionStoresInstructionsAndHistory() async throws {
        try requireAppleIntelligence()

        let conversationID = UUID()
        let runtimeStore = ConversationRuntimeStore()
        let capability = AppleFoundationLlmCapability(
            snapshot: ProviderSnapshot(
                id: UUID(),
                capability: .llm,
                kind: .apple,
                label: "Apple Foundation",
                baseURL: ""
            ),
            languageResolver: { "en" },
            dateProvider: { Date(timeIntervalSince1970: 0) },
            runtimeStore: runtimeStore
        )

        let instructions = ["SYS", "SUMMARY0"]
        let history = [
            PromptChunk(role: .assistant, content: "Hi"),
            PromptChunk(role: .user, content: "You?")
        ]
        try await capability.ensureSession(
            conversationID: conversationID,
            instructions: instructions,
            history: history,
            tools: [ClientToolRegistry.nearbyPlaces.definition(enabled: true)]
        )

        let stored = await runtimeStore.existingConversationSession(
            for: conversationID
        )
        guard let box = stored as? AppleStatefulSessionBox else {
            XCTFail("Expected AppleStatefulSessionBox")
            return
        }
        let parsed = AppleTranscriptUtils().extract(
            transcript: box.session.transcript,
            dropLastUser: false
        )
        XCTAssertEqual(parsed.instructions, instructions)
        XCTAssertEqual(parsed.history, history)
        guard case let .instructions(instructionEntry) = box.session.transcript[0] else {
            XCTFail("Expected first transcript entry to be instructions")
            return
        }
        XCTAssertEqual(AppleTranscriptUtils().segmentsText(instructionEntry.segments), "SYS")
    }

    func testEnsureSessionSynthesizesInstructionsEntryForToolsWithoutSystemPrompt() async throws {
        try requireAppleIntelligence()

        let conversationID = UUID()
        let runtimeStore = ConversationRuntimeStore()
        let capability = AppleFoundationLlmCapability(
            snapshot: ProviderSnapshot(
                id: UUID(),
                capability: .llm,
                kind: .apple,
                label: "Apple Foundation",
                baseURL: ""
            ),
            languageResolver: { "en" },
            dateProvider: { Date(timeIntervalSince1970: 0) },
            runtimeStore: runtimeStore
        )

        try await capability.ensureSession(
            conversationID: conversationID,
            instructions: [],
            history: [PromptChunk(role: .user, content: "Hi")],
            tools: [ClientToolRegistry.nearbyPlaces.definition(enabled: true)]
        )

        let stored = await runtimeStore.existingConversationSession(
            for: conversationID
        )
        guard let box = stored as? AppleStatefulSessionBox else {
            XCTFail("Expected AppleStatefulSessionBox")
            return
        }
        guard case let .instructions(instructionEntry) = box.session.transcript[0] else {
            XCTFail("Expected tools to synthesize an instructions entry")
            return
        }
        XCTAssertTrue(AppleTranscriptUtils().segmentsText(instructionEntry.segments).isEmpty)
        guard case let .prompt(promptEntry) = box.session.transcript[1] else {
            XCTFail("Expected user prompt after synthesized instructions entry")
            return
        }
        XCTAssertEqual(AppleTranscriptUtils().segmentsText(promptEntry.segments), "Hi")
    }

    func testPromptHistoryPassesThroughEnvelope() {
        let envelope = PromptEnvelope(
            mode: .text,
            language: .appPreferred,
            history: [
                PromptChunk(role: .user, content: "OnlyUser")
            ]
        )

        XCTAssertEqual(
            envelope.history,
            [PromptChunk(role: .user, content: "OnlyUser")]
        )
    }

    private func requireAppleIntelligence(
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws {
        if case let .unavailable(reason) = SystemLanguageModel.default.availability {
            throw XCTSkip("Apple Intelligence unavailable: \(reason)", file: file, line: line)
        }
    }
}

@available(iOS 26, macOS 26, *)
private func collect(_ stream: AsyncStream<InferenceEvent>) async -> [InferenceEvent] {
    var events: [InferenceEvent] = []
    for await event in stream {
        events.append(event)
    }
    return events
}
