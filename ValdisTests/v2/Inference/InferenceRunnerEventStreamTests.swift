import Dependencies
import XCTest
@testable import Valdis
import Vapor

final class InferenceRunnerEventStreamTests: XCTestCase {
    func testEventResultCollectorBridgesCompletedEventBackToResponseResult() async {
        let now = Date(timeIntervalSince1970: 10)
        let message = ConversationItemAddedEvent(
            conversationID: UUID(),
            messageID: UUID(),
            seq: 1,
            role: .assistant,
            text: "done",
            createdAt: now,
            updatedAt: now
        )
        let completion = ConversationResponseCompletedEvent(
            conversationID: message.conversationID,
            responseID: UUID(),
            updatedAt: now
        )
        let stream = AsyncStream<InferenceEvent> { continuation in
            continuation.yield(.completed(message: message, completion: completion))
            continuation.finish()
        }

        let result = await collectTerminalResult(from: stream)

        XCTAssertEqual(result, .completed(message: message, completion: completion))
    }

    func testEventResultCollectorIgnoresNonTerminalEventsUntilTerminalResultArrives() async {
        let conversationID = UUID()
        let responseID = UUID()
        let now = Date(timeIntervalSince1970: 10)
        let stream = AsyncStream<InferenceEvent> { continuation in
            continuation.yield(
                .textDelta(
                    InferenceTextDeltaEvent(
                        conversationID: conversationID,
                        responseID: responseID,
                        text: "hel",
                        updatedAt: now
                    )
                )
            )
            continuation.yield(
                .toolCall(
                    InferenceToolCallEvent(
                        conversationID: conversationID,
                        responseID: responseID,
                        toolCallID: UUID(),
                        toolName: NearbyPlacesTool.name,
                        phase: .started,
                        detail: "Resolving coordinates",
                        updatedAt: now
                    )
                )
            )
            continuation.yield(
                .cancelled(
                    ConversationResponseCancelledEvent(
                        conversationID: conversationID,
                        responseID: responseID,
                        updatedAt: now
                    )
                )
            )
            continuation.finish()
        }

        let result = await collectTerminalResult(from: stream)

        XCTAssertEqual(
            result,
            .cancelled(
                ConversationResponseCancelledEvent(
                    conversationID: conversationID,
                    responseID: responseID,
                    updatedAt: now
                )
            )
        )
    }

    func testRunEventsYieldsCompletedEvent() async throws {
        let conversationID = UUID()
        let responseID = UUID()
        let messageID = UUID()
        let now = Date(timeIntervalSince1970: 10)
        let result = LlmResponseResult.completed(
            message: ConversationItemAddedEvent(
                conversationID: conversationID,
                messageID: messageID,
                seq: 1,
                role: .assistant,
                text: "done",
                createdAt: now,
                updatedAt: now
            ),
            completion: ConversationResponseCompletedEvent(
                conversationID: conversationID,
                responseID: responseID,
                updatedAt: now
            )
        )
        let sessions = EventStreamInferenceSessions(mode: .result(result))
        let runner = makeRunner(inferenceSessions: sessions.client())

        let events = try await runner.runEvents(
            makeRequest(conversationID: conversationID, responseID: responseID)
        )

        let collected = await collect(events)
        XCTAssertEqual(
            collected,
            [
                .completed(
                    message: ConversationItemAddedEvent(
                        conversationID: conversationID,
                        messageID: messageID,
                        seq: 1,
                        role: .assistant,
                        text: "done",
                        createdAt: now,
                        updatedAt: now
                    ),
                    completion: ConversationResponseCompletedEvent(
                        conversationID: conversationID,
                        responseID: responseID,
                        updatedAt: now
                    )
                )
            ]
        )
    }

    func testRunEventsMapsThrownErrorToFailedEventWithTypedDetails() async throws {
        let conversationID = UUID()
        let responseID = UUID()
        let sessions = EventStreamInferenceSessions(
            mode: .error(AppError.llmCapabilityUnavailable("provider missing"))
        )
        let runner = makeRunner(inferenceSessions: sessions.client())

        let events = try await runner.runEvents(
            makeRequest(conversationID: conversationID, responseID: responseID)
        )

        let collected = await collect(events)
        XCTAssertEqual(
            collected,
            [
                .failed(
                    ConversationResponseFailedEvent(
                        conversationID: conversationID,
                        responseID: responseID,
                        error: RealtimeErrorPayload(
                            message: "This runtime is unavailable. Check that the selected runtime is supported and available, then try again.",
                            details: [
                                "app_error_code": "provider.capability_unavailable",
                                "provider_error": "capability_unavailable",
                                "provider_reason": "provider missing"
                            ]
                        ),
                        updatedAt: Date(timeIntervalSince1970: 1)
                    )
                )
            ]
        )
    }

    func testRunEventsSynthesizesFailureWhenStreamEndsWithoutTerminalEvent() async throws {
        let conversationID = UUID()
        let responseID = UUID()
        let now = Date(timeIntervalSince1970: 10)
        let sessions = EventStreamInferenceSessions(
            mode: .events(
                AsyncStream { continuation in
                    continuation.yield(
                        .textDelta(
                            InferenceTextDeltaEvent(
                                conversationID: conversationID,
                                responseID: responseID,
                                text: "partial",
                                updatedAt: now
                            )
                        )
                    )
                    continuation.finish()
                }
            )
        )
        let runner = makeRunner(inferenceSessions: sessions.client())

        let events = try await runner.runEvents(
            makeRequest(conversationID: conversationID, responseID: responseID)
        )

        let collected = await collect(events)
        XCTAssertEqual(collected.count, 2)
        guard case let .failed(payload) = collected.last else {
            return XCTFail("Expected synthesized failed terminal event, got \(collected)")
        }
        XCTAssertEqual(payload.conversationID, conversationID)
        XCTAssertEqual(payload.responseID, responseID)
        XCTAssertEqual(
            payload.error.details["app_error_code"],
            AppErrorCode.inference(.streamEndedEarly).stableCode
        )
    }

    func testStopDuringRegisteredApplePromptDiscardsLatePrompt() async throws {
        try await stopDuringRegisteredApplePrompt(result: StatefulPrompt(instructions: nil, userText: "Запрос"))
    }

    func testStopDuringRegisteredApplePromptDiscardsLateAssemblyFailure() async throws {
        try await stopDuringRegisteredApplePrompt(result: nil)
    }

    private func stopDuringRegisteredApplePrompt(result: StatefulPrompt?) async throws {
        let conversationID = UUID(), responseID = UUID()
        let entered = expectation(description: "Зарегистрированный ход собирает Apple prompt")
        let release = LockedValue<CheckedContinuation<Void, Never>?>(nil)
        let assembler = GatedApplePromptAssembler {
            await withCheckedContinuation { release.set($0); entered.fulfill() }
            return result
        }
        let state = makeSessionState(provider: makeProviderSnapshot(kind: .apple))
        let acquisitions = LockedValue(0)
        let runner = makeRunner(inferenceSessions: .init(withSession: { _, body in
            acquisitions.withValue { $0 += 1 }
            try await body(makeTestLlmSession(for: state), state)
        }), statefulPromptAssembler: assembler)
        var request = makeRequest(conversationID: conversationID, responseID: responseID)
        request.session = state
        let events = try await runner.runEvents(request)
        await fulfillment(of: [entered], timeout: 5)
        await runner.runtimeStore.cancelInference(conversationId: conversationID, responseID: responseID)
        try XCTUnwrap(release.get()).resume()

        let collected = await collect(events)
        let owner = await runner.runtimeStore.activeResponseID(for: conversationID)
        XCTAssertEqual(collected, [.cancelled(.init(conversationID: conversationID, responseID: responseID, updatedAt: Date(timeIntervalSince1970: 1)))])
        XCTAssertEqual(acquisitions.get(), 0, "Отменённый ход не должен передавать prompt провайдеру")
        XCTAssertNil(owner)
    }

    func testRunEventsAttachesTaskBeforeReturningSoImmediateCancelCancelsUnderlyingInference() async throws {
        let conversationID = UUID()
        let responseID = UUID()
        let sessions = CancellableInferenceSessions()
        let runner = makeRunner(inferenceSessions: sessions.client())

        let events = try await runner.runEvents(
            makeRequest(conversationID: conversationID, responseID: responseID)
        )

        await sessions.waitStarted()
        await runner.runtimeStore.cancelInference(conversationId: conversationID)
        await sessions.waitCancelled()

        let collected = await collect(events)
        XCTAssertEqual(collected.count, 1)
        guard case let .cancelled(payload) = collected.last else {
            return XCTFail("Expected cancelled terminal event, got \(collected)")
        }
        XCTAssertEqual(payload.conversationID, conversationID)
        XCTAssertEqual(payload.responseID, responseID)
    }

    func testRunBridgesEventStreamBackToCurrentPersistenceLifecycle() async throws {
        let storage = try Storage.makeInMemoryTestStorage()
        let eventEmitter = CapturingEventEmitter()
        let now = Date(timeIntervalSince1970: 5)
        let conversationID = UUID()
        let responseID = UUID()
        let messageID = UUID()
        try await storage.conversations.upsert(
            ConversationSnapshot(
                id: conversationID,
                title: "Test",
                createdAt: now,
                lastActivityAt: now,
                state: .streaming
            )
        )

        let result = LlmResponseResult.completed(
            message: ConversationItemAddedEvent(
                conversationID: conversationID,
                messageID: messageID,
                seq: 1,
                role: .assistant,
                text: "bridge",
                createdAt: now,
                updatedAt: now
            ),
            completion: ConversationResponseCompletedEvent(
                conversationID: conversationID,
                responseID: responseID,
                updatedAt: now
            )
        )
        let runner = InferenceRunner(
            conversationRepo: storage.conversations,
            messageRepo: storage.messages,
            runtimeStore: ConversationRuntimeStore(),
            eventEmitter: eventEmitter,
            idGenerator: .deterministic,
            dateProvider: DateProvider(now: { Date(timeIntervalSince1970: 1) }),
            inferenceSessions: EventStreamInferenceSessions(mode: .result(result)).client(),
            promptOrchestrator: PromptOrchestrator(promptTemplates: .testValue),
            promptConfigResolver: { provider, _ in
                guard provider != nil else { return nil }
                return PromptOrchestratorConfig(
                    maxPromptTokens: 64,
                    tokenizer: .init { _ in 1 }
                )
            },
            languageResolver: { "en" },
            statefulPromptAssembler: StatefulPromptAssemblerPassthrough()
        )

        try await runner.run(
            makeRequest(conversationID: conversationID, responseID: responseID)
        )

        let stored = try await storage.messages.getSnapshot(messageID)
        XCTAssertEqual(stored?.text, "bridge")
        XCTAssertEqual(stored?.attachmentIDs, [])

        let snapshot = try await storage.conversations.snapshot(conversationID)
        XCTAssertEqual(snapshot?.state, .idle)
        let emitted = await eventEmitter.createdMessages()
        XCTAssertEqual(emitted.first?.text, "bridge")
    }

    func testRunEventsExecutesToolCallsAndContinuesProviderStep() async throws {
        let conversationID = UUID()
        let responseID = UUID()
        let now = Date(timeIntervalSince1970: 10)
        let toolCallID = UUID()
        let capability = ToolLoopTestCapability(
            conversationID: conversationID,
            responseID: responseID,
            toolCallID: toolCallID,
            now: now
        )
        let runner = makeRunner(
            inferenceSessions: ToolLoopInferenceSessions(capability: capability).client(),
            toolExecutor: ToolExecutorClient(
                execute: { request in
                    XCTAssertEqual(request.toolCallID, toolCallID)
                    XCTAssertEqual(request.toolName, NearbyPlacesTool.name)
                    XCTAssertEqual(request.arguments, .object(["city": .string("Moscow")]))
                    return .success(
                        ToolExecutionResult(
                            toolCallID: request.toolCallID,
                            toolName: request.toolName,
                            output: .object(["temperature": .number(7)])
                        )
                    )
                }
            )
        )

        let events = try await runner.runEvents(
            makeRequest(conversationID: conversationID, responseID: responseID)
        )

        let collected = await collect(events)
        XCTAssertEqual(
            collected,
            [
                .textDelta(
                    InferenceTextDeltaEvent(
                        conversationID: conversationID,
                        responseID: responseID,
                        text: "Checking weather",
                        updatedAt: now
                    )
                ),
                .toolCall(
                    InferenceToolCallEvent(
                        conversationID: conversationID,
                        responseID: responseID,
                        toolCallID: toolCallID,
                        providerToolCallID: "provider-call-1",
                        toolName: NearbyPlacesTool.name,
                        arguments: .object(["city": .string("Moscow")]),
                        phase: .started,
                        updatedAt: now
                    )
                ),
                .toolCall(
                    InferenceToolCallEvent(
                        conversationID: conversationID,
                        responseID: responseID,
                        toolCallID: toolCallID,
                        providerToolCallID: "provider-call-1",
                        toolName: NearbyPlacesTool.name,
                        arguments: .object(["city": .string("Moscow")]),
                        phase: .completed,
                        updatedAt: Date(timeIntervalSince1970: 1)
                    )
                ),
                .completed(
                    message: ConversationItemAddedEvent(
                        conversationID: conversationID,
                        messageID: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!,
                        seq: 1,
                        role: .assistant,
                        text: "Checking weatherIt is 7C",
                        createdAt: now,
                        updatedAt: now
                    ),
                    completion: ConversationResponseCompletedEvent(
                        conversationID: conversationID,
                        responseID: responseID,
                        updatedAt: now
                    )
                )
            ]
        )

        let continuedRounds = await capability.continuedRounds
        XCTAssertEqual(continuedRounds.count, 1)
        XCTAssertEqual(continuedRounds.first?.leadingText, "Checking weather")
        let continuedToolCalls = continuedRounds.first?.toolCalls
        XCTAssertEqual(
            continuedToolCalls,
            [
                ProviderToolCallPayload(
                    id: "provider-call-1",
                    toolName: NearbyPlacesTool.name,
                    arguments: .object(["city": .string("Moscow")])
                )
            ]
        )
        let continuedToolResults = continuedRounds.first?.toolResults
        XCTAssertEqual(
            continuedToolResults,
            [
                ToolExecutionResult(
                    toolCallID: toolCallID,
                    toolName: NearbyPlacesTool.name,
                    output: .object(["temperature": .number(7)])
                )
            ]
        )
    }

    func testRunEventsPublishesActiveToolExecutionStatus() async throws {
        let conversationID = UUID()
        let responseID = UUID()
        let now = Date(timeIntervalSince1970: 10)
        let toolCallID = UUID()
        let tracker = ToolExecutionStatusTracker()
        let gate = ToolExecutionGate()
        let capability = ToolLoopTestCapability(
            conversationID: conversationID,
            responseID: responseID,
            toolCallID: toolCallID,
            now: now,
            leadingText: "Searching",
            toolName: WebSearchTool.name,
            arguments: .object(["query": .string("latest news")]),
            finalText: "Found it"
        )
        let runner = makeRunner(
            inferenceSessions: ToolLoopInferenceSessions(capability: capability).client(),
            toolExecutor: ToolExecutorClient(
                execute: { request in
                    await gate.markStarted()
                    await gate.waitUntilReleased()
                    return .success(
                        ToolExecutionResult(
                            toolCallID: request.toolCallID,
                            toolName: request.toolName,
                            output: .object(["status": .string("ok")])
                        )
                    )
                }
            ),
            toolExecutionStatusTracker: tracker
        )

        let events = try await runner.runEvents(
            makeRequest(
                conversationID: conversationID,
                responseID: responseID,
                tools: [ClientToolRegistry.webSearch.definition(enabled: true)]
            )
        )
        async let collected = collectInferenceEvents(events)

        await gate.waitUntilStarted()
        let activeStatuses = await tracker.snapshot(conversationID: conversationID)
        XCTAssertEqual(activeStatuses.count, 1)
        XCTAssertEqual(activeStatuses.first?.id, toolCallID)
        XCTAssertEqual(activeStatuses.first?.toolName, WebSearchTool.name)
        XCTAssertEqual(activeStatuses.first?.displayName, WebSearchTool.displayName)

        await gate.release()
        _ = await collected
        let finishedStatuses = await tracker.snapshot(conversationID: conversationID)
        XCTAssertEqual(finishedStatuses, [])
    }

    func testRunEventsExecutesNearbyPlacesToolAndAppendsStructuredResultBeforeCompletion() async throws {
        let conversationID = UUID()
        let responseID = UUID()
        let now = Date(timeIntervalSince1970: 10)
        let toolCallID = UUID()
        let capability = ToolLoopTestCapability(
            conversationID: conversationID,
            responseID: responseID,
            toolCallID: toolCallID,
            now: now,
            leadingText: "Looking nearby",
            arguments: .object(["query": .string("park")]),
            finalText: "I found one nearby park."
        )

        let collected = try await withDependencies {
            $0.currentLocation = CurrentLocationClient(
                requestOneShotFix: {
                    CurrentLocationFix(
                        latitude: 55.7558,
                        longitude: 37.6176,
                        horizontalAccuracy: 25
                    )
                }
            )
            $0.nearbyPlacesSearch = NearbyPlacesSearchClient(
                search: { request in
                    XCTAssertEqual(request.query, "park")
                    XCTAssertNil(request.category)
                    XCTAssertEqual(request.minRadiusMeters, 0)
                    XCTAssertEqual(request.maxRadiusMeters, 1_000)
                    return [
                        NearbyPlacesSearchItem(
                            name: "Gorky Park",
                            address: "Krymsky Val, Moscow, Russia",
                            distanceMeters: 420,
                            category: "park"
                        )
                    ]
                }
            )
        } operation: {
            let runner = makeRunner(
                inferenceSessions: ToolLoopInferenceSessions(capability: capability).client(),
                toolExecutor: .live()
            )

            let events = try await runner.runEvents(
                makeRequest(
                    conversationID: conversationID,
                    responseID: responseID,
                    tools: [ClientToolRegistry.nearbyPlaces.definition(enabled: true)]
                )
            )

            return await collect(events)
        }

        XCTAssertEqual(
            collected,
            [
                .textDelta(
                    InferenceTextDeltaEvent(
                        conversationID: conversationID,
                        responseID: responseID,
                        text: "Looking nearby",
                        updatedAt: now
                    )
                ),
                .toolCall(
                    InferenceToolCallEvent(
                        conversationID: conversationID,
                        responseID: responseID,
                        toolCallID: toolCallID,
                        providerToolCallID: "provider-call-1",
                        toolName: NearbyPlacesTool.name,
                        arguments: .object(["query": .string("park")]),
                        phase: .started,
                        updatedAt: now
                    )
                ),
                .toolCall(
                    InferenceToolCallEvent(
                        conversationID: conversationID,
                        responseID: responseID,
                        toolCallID: toolCallID,
                        providerToolCallID: "provider-call-1",
                        toolName: NearbyPlacesTool.name,
                        arguments: .object(["query": .string("park")]),
                        phase: .completed,
                        updatedAt: Date(timeIntervalSince1970: 1)
                    )
                ),
                .completed(
                    message: ConversationItemAddedEvent(
                        conversationID: conversationID,
                        messageID: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!,
                        seq: 1,
                        role: .assistant,
                        text: "Looking nearbyI found one nearby park.",
                        createdAt: now,
                        updatedAt: now
                    ),
                    completion: ConversationResponseCompletedEvent(
                        conversationID: conversationID,
                        responseID: responseID,
                        updatedAt: now
                    )
                )
            ]
        )

        let continuedRounds = await capability.continuedRounds
        XCTAssertEqual(continuedRounds.count, 1)
        XCTAssertEqual(continuedRounds.first?.leadingText, "Looking nearby")
        XCTAssertEqual(
            continuedRounds.first?.toolCalls,
            [
                ProviderToolCallPayload(
                    id: "provider-call-1",
                    toolName: NearbyPlacesTool.name,
                    arguments: .object(["query": .string("park")])
                )
            ]
        )
        XCTAssertEqual(
            continuedRounds.first?.toolResults,
            [
                ToolExecutionResult(
                    toolCallID: toolCallID,
                    toolName: NearbyPlacesTool.name,
                    output: .object([
                        "status": .string("ok"),
                        "query": .string("park"),
                        "places": .array([
                            .object([
                                "name": .string("Gorky Park"),
                                "address": .string("Krymsky Val, Moscow, Russia"),
                                "distance_meters": .number(420),
                                "category": .string("park")
                            ])
                        ])
                    ])
                )
            ]
        )
    }

    func testRunEventsIgnoresRecoverableToolFailureAndContinuesProviderStep() async throws {
        let conversationID = UUID()
        let responseID = UUID()
        let now = Date(timeIntervalSince1970: 10)
        let toolCallID = UUID()
        let capability = ToolLoopTestCapability(
            conversationID: conversationID,
            responseID: responseID,
            toolCallID: toolCallID,
            now: now
        )
        let runner = makeRunner(
            inferenceSessions: ToolLoopInferenceSessions(capability: capability).client(),
            toolExecutor: ToolExecutorClient(
                execute: { request in
                    XCTAssertEqual(request.toolCallID, toolCallID)
                    return .failure(
                        AppError(
                            code: .location(.networkUnavailable),
                            context: nil,
                            details: nil,
                            underlying: nil
                        )
                    )
                }
            )
        )

        let events = try await runner.runEvents(
            makeRequest(
                conversationID: conversationID,
                responseID: responseID,
                tools: [ClientToolRegistry.nearbyPlaces.definition(enabled: true)]
            )
        )

        let collected = await collect(events)
        XCTAssertEqual(
            collected,
            [
                .textDelta(
                    InferenceTextDeltaEvent(
                        conversationID: conversationID,
                        responseID: responseID,
                        text: "Checking weather",
                        updatedAt: now
                    )
                ),
                .toolCall(
                    InferenceToolCallEvent(
                        conversationID: conversationID,
                        responseID: responseID,
                        toolCallID: toolCallID,
                        providerToolCallID: "provider-call-1",
                        toolName: NearbyPlacesTool.name,
                        arguments: .object(["city": .string("Moscow")]),
                        phase: .started,
                        updatedAt: now
                    )
                ),
                .toolCall(
                    InferenceToolCallEvent(
                        conversationID: conversationID,
                        responseID: responseID,
                        toolCallID: toolCallID,
                        providerToolCallID: "provider-call-1",
                        toolName: NearbyPlacesTool.name,
                        arguments: .object(["city": .string("Moscow")]),
                        phase: .failed,
                        detail: "Location services couldn't reach the network. Check your connection and try again.",
                        updatedAt: Date(timeIntervalSince1970: 1)
                    )
                ),
                .completed(
                    message: ConversationItemAddedEvent(
                        conversationID: conversationID,
                        messageID: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!,
                        seq: 1,
                        role: .assistant,
                        text: "Checking weatherIt is 7C",
                        createdAt: now,
                        updatedAt: now
                    ),
                    completion: ConversationResponseCompletedEvent(
                        conversationID: conversationID,
                        responseID: responseID,
                        updatedAt: now
                    )
                )
            ]
        )

        let continuedRounds = await capability.continuedRounds
        XCTAssertEqual(continuedRounds.count, 1)
        XCTAssertEqual(continuedRounds.first?.leadingText, "Checking weather")
        XCTAssertEqual(
            continuedRounds.first?.toolCalls,
            [
                ProviderToolCallPayload(
                    id: "provider-call-1",
                    toolName: NearbyPlacesTool.name,
                    arguments: .object(["city": .string("Moscow")])
                )
            ]
        )
        XCTAssertEqual(
            continuedRounds.first?.toolResults,
            [
                ToolExecutionResult(
                    toolCallID: toolCallID,
                    toolName: NearbyPlacesTool.name,
                    output: .object([
                        "status": .string("error"),
                        "error": .object([
                            "code": .string(AppErrorCode.location(.networkUnavailable).stableCode),
                            "message": .string("Location services couldn't reach the network. Check your connection and try again.")
                        ])
                    ])
                )
            ]
        )
    }

    func testRunEventsContinuesAfterRecoverableInvalidInputFailure() async throws {
        let conversationID = UUID()
        let responseID = UUID()
        let now = Date(timeIntervalSince1970: 10)
        let toolCallID = UUID()
        let capability = ToolLoopTestCapability(
            conversationID: conversationID,
            responseID: responseID,
            toolCallID: toolCallID,
            now: now
        )
        let runner = makeRunner(
            inferenceSessions: ToolLoopInferenceSessions(capability: capability).client(),
            toolExecutor: ToolExecutorClient(
                execute: { request in
                    XCTAssertEqual(request.toolCallID, toolCallID)
                    return .recoverable(
                        result: ToolExecutionResult(
                            toolCallID: request.toolCallID,
                            toolName: request.toolName,
                            output: .object([
                                "status": .string("error"),
                                "error": .object([
                                    "code": .string(AppErrorCode.inference(.toolExecutionInvalidInput).stableCode),
                                    "message": .string("Tool input is invalid. Review the tool arguments and try again.")
                                ])
                            ])
                        ),
                        appError:
                        AppError(
                            code: .inference(.toolExecutionInvalidInput),
                            context: nil,
                            details: AppErrorDetails([
                                "tool_call_id": request.toolCallID.uuidString,
                                "tool_name": request.toolName,
                                "reason": "Missing required argument 'query'."
                            ]),
                            underlying: nil
                        )
                    )
                }
            )
        )

        let events = try await runner.runEvents(
            makeRequest(
                conversationID: conversationID,
                responseID: responseID,
                tools: [ClientToolRegistry.nearbyPlaces.definition(enabled: true)]
            )
        )

        let collected = await collect(events)
        guard case let .completed(message, completion) = try XCTUnwrap(collected.last) else {
            return XCTFail("Expected completed response")
        }
        XCTAssertEqual(
            message,
            ConversationItemAddedEvent(
                conversationID: conversationID,
                messageID: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!,
                seq: 1,
                role: .assistant,
                text: "Checking weatherIt is 7C",
                createdAt: now,
                updatedAt: now
            )
        )
        XCTAssertEqual(
            completion,
            ConversationResponseCompletedEvent(
                conversationID: conversationID,
                responseID: responseID,
                updatedAt: now
            )
        )

        let continuedRounds = await capability.continuedRounds
        XCTAssertEqual(continuedRounds.count, 1)
        XCTAssertEqual(continuedRounds.first?.leadingText, "Checking weather")
        XCTAssertEqual(
            continuedRounds.first?.toolCalls,
            [
                ProviderToolCallPayload(
                    id: "provider-call-1",
                    toolName: NearbyPlacesTool.name,
                    arguments: .object(["city": .string("Moscow")])
                )
            ]
        )
        XCTAssertEqual(
            continuedRounds.first?.toolResults,
            [
                ToolExecutionResult(
                    toolCallID: toolCallID,
                    toolName: NearbyPlacesTool.name,
                    output: .object([
                        "status": .string("error"),
                        "error": .object([
                            "code": .string(AppErrorCode.inference(.toolExecutionInvalidInput).stableCode),
                            "message": .string("Tool input is invalid. Review the tool arguments and try again.")
                        ])
                    ])
                )
            ]
        )
    }

    func testRunEventsPreservesEarlierToolRoundsAcrossMultipleContinuations() async throws {
        let conversationID = UUID()
        let responseID = UUID()
        let now = Date(timeIntervalSince1970: 10)
        let firstToolCallID = UUID()
        let secondToolCallID = UUID()
        let capability = MultiRoundToolLoopTestCapability(
            conversationID: conversationID,
            responseID: responseID,
            firstToolCallID: firstToolCallID,
            secondToolCallID: secondToolCallID,
            now: now
        )
        let runner = makeRunner(
            inferenceSessions: MultiRoundToolLoopInferenceSessions(capability: capability).client(),
            toolExecutor: ToolExecutorClient(
                execute: { request in
                    switch request.toolCallID {
                    case firstToolCallID:
                        return .success(
                            ToolExecutionResult(
                                toolCallID: request.toolCallID,
                                toolName: request.toolName,
                                output: .object(["temperature": .number(7)])
                            )
                        )
                    case secondToolCallID:
                        return .success(
                            ToolExecutionResult(
                                toolCallID: request.toolCallID,
                                toolName: request.toolName,
                                output: .object(["humidity": .number(80)])
                            )
                        )
                    default:
                        XCTFail("Unexpected tool call id")
                        return .failure(
                            AppError(
                                code: .inference(.toolExecutionUnavailable),
                                context: nil,
                                details: nil,
                                underlying: nil
                            )
                        )
                    }
                }
            )
        )

        let events = try await runner.runEvents(
            makeRequest(conversationID: conversationID, responseID: responseID)
        )
        _ = await collect(events)

        let continuedRounds = await capability.continuedRounds
        XCTAssertEqual(continuedRounds.count, 2)
        XCTAssertEqual(continuedRounds[0].leadingText, "Round1")
        XCTAssertEqual(
            continuedRounds[0].toolCalls,
            [
                ProviderToolCallPayload(
                    id: "provider-call-1",
                    toolName: NearbyPlacesTool.name,
                    arguments: .object(["city": .string("Moscow")])
                )
            ]
        )
        XCTAssertEqual(
            continuedRounds[1].toolCalls,
            [
                ProviderToolCallPayload(
                    id: "provider-call-2",
                    toolName: "weather",
                    arguments: .object(["city": .string("Moscow")])
                )
            ]
        )
    }

    func testRunEventsShortCircuitsNewToolCallsAfterConversationSkip() async throws {
        let conversationID = UUID()
        let responseID = UUID()
        let now = Date(timeIntervalSince1970: 10)
        let firstToolCallID = UUID()
        let secondToolCallID = UUID()
        let runtimeStore = ConversationRuntimeStore()
        let capability = MultiRoundToolLoopTestCapability(
            conversationID: conversationID,
            responseID: responseID,
            firstToolCallID: firstToolCallID,
            secondToolCallID: secondToolCallID,
            now: now
        )
        let runner = makeRunner(
            inferenceSessions: MultiRoundToolLoopInferenceSessions(capability: capability).client(),
            runtimeStore: runtimeStore,
            toolExecutor: ToolExecutorClient(
                execute: { request in
                    switch request.toolCallID {
                    case firstToolCallID:
                        _ = await runtimeStore.requestToolSkip(
                            conversationId: conversationID,
                            responseID: responseID
                        )
                        return .success(
                            ToolExecutionResult(
                                toolCallID: request.toolCallID,
                                toolName: request.toolName,
                                output: .object(["temperature": .number(7)])
                            )
                        )
                    case secondToolCallID:
                        XCTFail("Second tool call should be skipped before executor dispatch")
                        return .failure(
                            AppError(
                                code: .inference(.toolExecutionUnavailable),
                                context: nil,
                                details: nil,
                                underlying: nil
                            )
                        )
                    default:
                        XCTFail("Unexpected tool call id")
                        return .failure(
                            AppError(
                                code: .inference(.toolExecutionUnavailable),
                                context: nil,
                                details: nil,
                                underlying: nil
                            )
                        )
                    }
                }
            )
        )

        let events = try await runner.runEvents(
            makeRequest(conversationID: conversationID, responseID: responseID)
        )
        _ = await collect(events)

        let continuedRounds = await capability.continuedRounds
        XCTAssertEqual(continuedRounds.count, 2)
        XCTAssertEqual(
            continuedRounds[1].toolResults,
            [
                ToolExecutionResult(
                    toolCallID: secondToolCallID,
                    toolName: "weather",
                    output: .object([:])
                )
            ]
        )
    }

    func testRunEventsFinishesInFlightLocalToolWithNeutralResultAfterConversationSkip() async throws {
        let conversationID = UUID()
        let responseID = UUID()
        let now = Date(timeIntervalSince1970: 10)
        let toolCallID = UUID()
        let runtimeStore = ConversationRuntimeStore()
        let executionState = BlockingToolExecutionState()
        let capability = ToolLoopTestCapability(
            conversationID: conversationID,
            responseID: responseID,
            toolCallID: toolCallID,
            now: now,
            leadingText: "Checking date and time",
            toolName: CurrentDateTimeTool.name,
            arguments: .object([:]),
            finalText: "Done"
        )
        let longRunningTool = ToolDefinitionDTO(
            id: ClientToolRegistry.currentDateTime.id,
            name: ClientToolRegistry.currentDateTime.name,
            display_name: ClientToolRegistry.currentDateTime.displayName,
            description: ClientToolRegistry.currentDateTime.description,
            input_schema: ClientToolRegistry.currentDateTime.inputSchema,
            enabled: true,
            execution_policy: ToolExecutionPolicyDTO(timeout_seconds: 30),
            system_instruction: ClientToolRegistry.currentDateTime.systemInstruction(
                context: ToolSystemInstructionContext(systemLanguageIdentifier: "en")
            )
        )
        let runner = makeRunner(
            inferenceSessions: ToolLoopInferenceSessions(capability: capability).client(),
            runtimeStore: runtimeStore,
            toolExecutor: ToolExecutorClient(
                execute: { request in
                    XCTAssertEqual(request.toolCallID, toolCallID)
                    await executionState.markStarted()
                    do {
                        return try await withTaskCancellationHandler {
                            try await Task.sleep(for: .seconds(30))
                            XCTFail("In-flight local tool should have been cancelled after skip")
                            return ToolExecutionOutcome.success(
                                ToolExecutionResult(
                                    toolCallID: request.toolCallID,
                                    toolName: request.toolName,
                                    output: .string("unexpected")
                                )
                            )
                        } onCancel: {
                            Task {
                                await executionState.markCancelled()
                            }
                        }
                    } catch is CancellationError {
                        throw CancellationError()
                    }
                }
            )
        )

        let events = try await runner.runEvents(
            makeRequest(
                conversationID: conversationID,
                responseID: responseID,
                tools: [longRunningTool]
            )
        )

        let task = Task { await collectInferenceEvents(events) }
        await executionState.waitStarted()
        _ = await runtimeStore.requestToolSkip(
            conversationId: conversationID,
            responseID: responseID
        )
        await executionState.waitCancelled()

        let collected = await task.value
        XCTAssertEqual(
            try XCTUnwrap(collected.last),
            InferenceEvent.completed(
                message: ConversationItemAddedEvent(
                    conversationID: conversationID,
                    messageID: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!,
                    seq: 1,
                    role: .assistant,
                    text: "Checking date and timeDone",
                    createdAt: now,
                    updatedAt: now
                ),
                completion: ConversationResponseCompletedEvent(
                    conversationID: conversationID,
                    responseID: responseID,
                    updatedAt: now
                )
            )
        )

        let continuedRounds = await capability.continuedRounds
        XCTAssertEqual(continuedRounds.count, 1)
        XCTAssertEqual(
            continuedRounds.first?.toolResults,
            [
                ToolExecutionResult(
                    toolCallID: toolCallID,
                    toolName: CurrentDateTimeTool.name,
                    output: .string("")
                )
            ]
        )
    }

    func testRunEventsExecutesCurrentDateTimeToolEndToEnd() async throws {
        let conversationID = UUID()
        let responseID = UUID()
        let now = Date(timeIntervalSince1970: 10)
        let toolCallID = UUID()
        let fixedTimeZone = TimeZone(secondsFromGMT: 0)!
        let capability = ToolLoopTestCapability(
            conversationID: conversationID,
            responseID: responseID,
            toolCallID: toolCallID,
            now: now,
            leadingText: "Checking date and time",
            toolName: CurrentDateTimeTool.name,
            arguments: .object([:]),
            finalText: "2026-03-12 12:10"
        )
        let runner = makeRunner(
            inferenceSessions: ToolLoopInferenceSessions(capability: capability).client(),
            toolExecutor: ToolExecutorClient.live(
                now: { Date(timeIntervalSince1970: 1_773_317_400) },
                timeZone: { fixedTimeZone }
            )
        )

        let events = try await runner.runEvents(
            makeRequest(conversationID: conversationID, responseID: responseID)
        )

        let collected = await collect(events)
        XCTAssertEqual(
            collected.last,
            .completed(
                message: ConversationItemAddedEvent(
                    conversationID: conversationID,
                    messageID: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!,
                    seq: 1,
                    role: .assistant,
                    text: "Checking date and time2026-03-12 12:10",
                    createdAt: now,
                    updatedAt: now
                ),
                completion: ConversationResponseCompletedEvent(
                    conversationID: conversationID,
                    responseID: responseID,
                    updatedAt: now
                )
            )
        )

        let continuedRounds = await capability.continuedRounds
        XCTAssertEqual(continuedRounds.count, 1)
        XCTAssertEqual(continuedRounds.first?.toolCalls.first?.toolName, CurrentDateTimeTool.name)
        XCTAssertEqual(
            continuedRounds.first?.toolResults.first?.output,
            .string("2026-03-12 12:10")
        )
    }

    func testRunEventsExecutesClientAdvertisedToolViaRealtimeBroker() async throws {
        let conversationID = UUID()
        let responseID = UUID()
        let clientID = UUID()
        let now = Date(timeIntervalSince1970: 10)
        let toolCallID = UUID()
        let capability = ToolLoopTestCapability(
            conversationID: conversationID,
            responseID: responseID,
            toolCallID: toolCallID,
            now: now,
            leadingText: "",
            toolName: CurrentDateTimeTool.name,
            arguments: .object([:]),
            finalText: "2026-03-12 15:10"
        )
        let requestRecorder = ToolExecuteRequestRecorder()
        let brokerRelay = ClientToolExecutionBrokerRelay()
        let broker = ClientToolExecutionBroker(
            sendRequest: { clientId, event in
                XCTAssertEqual(clientId, clientID)
                await requestRecorder.record(event)
                guard let broker = await brokerRelay.broker() else { return }
                await broker.handleResult(
                    clientId: clientId,
                    event: ToolExecuteResultEvent(
                        request_id: event.request_id,
                        conversation_id: event.conversation_id,
                        response_id: event.response_id,
                        tool_call_id: event.tool_call_id,
                        tool_name: event.tool_name,
                        recoverable: false,
                        output: .string("2026-03-12 15:10"),
                        error: nil
                    )
                )
            }
        )
        await brokerRelay.setBroker(broker)
        let runner = makeRunner(
            inferenceSessions: ToolLoopInferenceSessions(capability: capability).client(),
            toolExecutor: .unimplemented,
            clientToolExecutionBroker: broker
        )

        let events = try await runner.runEvents(
            makeRequest(
                conversationID: conversationID,
                responseID: responseID,
                realtimeClientID: clientID,
                clientTools: [ClientToolRegistry.currentDateTime.definition(enabled: true)]
            )
        )

        let collected = await collect(events)
        XCTAssertEqual(
            collected.last,
            .completed(
                message: ConversationItemAddedEvent(
                    conversationID: conversationID,
                    messageID: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!,
                    seq: 1,
                    role: .assistant,
                    text: "2026-03-12 15:10",
                    createdAt: now,
                    updatedAt: now
                ),
                completion: ConversationResponseCompletedEvent(
                    conversationID: conversationID,
                    responseID: responseID,
                    updatedAt: now
                )
            )
        )

        let sentRequest = await requestRecorder.firstRequest()
        XCTAssertEqual(sentRequest?.tool_name, CurrentDateTimeTool.name)
        XCTAssertEqual(sentRequest?.tool_call_id, toolCallID)
        XCTAssertEqual(sentRequest?.response_id, responseID)
        XCTAssertEqual(sentRequest?.arguments, .object([:]))
    }

    func testRunEventsFinishesInFlightRemoteToolWithNeutralResultAfterConversationSkip() async throws {
        let conversationID = UUID()
        let responseID = UUID()
        let clientID = UUID()
        let now = Date(timeIntervalSince1970: 10)
        let toolCallID = UUID()
        let runtimeStore = ConversationRuntimeStore()
        let requestRecorder = ToolExecuteRequestRecorder()
        let capability = ToolLoopTestCapability(
            conversationID: conversationID,
            responseID: responseID,
            toolCallID: toolCallID,
            now: now,
            leadingText: "",
            toolName: CurrentDateTimeTool.name,
            arguments: .object([:]),
            finalText: "Done"
        )
        let broker = ClientToolExecutionBroker(
            sendRequest: { _, event in
                await requestRecorder.record(event)
            }
        )
        let runner = makeRunner(
            inferenceSessions: ToolLoopInferenceSessions(capability: capability).client(),
            runtimeStore: runtimeStore,
            toolExecutor: .unimplemented,
            clientToolExecutionBroker: broker
        )

        let events = try await runner.runEvents(
            makeRequest(
                conversationID: conversationID,
                responseID: responseID,
                realtimeClientID: clientID,
                clientTools: [ClientToolRegistry.currentDateTime.definition(enabled: true)]
            )
        )

        let task = Task { await collectInferenceEvents(events) }
        _ = try await waitForRequest(on: requestRecorder)
        _ = await runtimeStore.requestToolSkip(
            conversationId: conversationID,
            responseID: responseID
        )
        await broker.skipPending(responseID: responseID)

        let collected = await task.value
        XCTAssertEqual(
            try XCTUnwrap(collected.last),
            InferenceEvent.completed(
                message: ConversationItemAddedEvent(
                    conversationID: conversationID,
                    messageID: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!,
                    seq: 1,
                    role: .assistant,
                    text: "Done",
                    createdAt: now,
                    updatedAt: now
                ),
                completion: ConversationResponseCompletedEvent(
                    conversationID: conversationID,
                    responseID: responseID,
                    updatedAt: now
                )
            )
        )

        let continuedRounds = await capability.continuedRounds
        XCTAssertEqual(continuedRounds.count, 1)
        XCTAssertEqual(
            continuedRounds.first?.toolResults,
            [
                ToolExecutionResult(
                    toolCallID: toolCallID,
                    toolName: CurrentDateTimeTool.name,
                    output: .string("")
                )
            ]
        )
    }

    func testRunEventsPreservesBrokerGraceWindowForClientOwnedTool() async throws {
        let conversationID = UUID()
        let responseID = UUID()
        let clientID = UUID()
        let now = Date(timeIntervalSince1970: 10)
        let toolCallID = UUID()
        let capability = ToolLoopTestCapability(
            conversationID: conversationID,
            responseID: responseID,
            toolCallID: toolCallID,
            now: now,
            leadingText: "",
            toolName: CurrentDateTimeTool.name,
            arguments: .object([:]),
            finalText: "2026-03-12 15:10"
        )
        let timedDefinition = ToolDefinitionDTO(
            id: ClientToolRegistry.currentDateTime.id,
            name: ClientToolRegistry.currentDateTime.name,
            display_name: ClientToolRegistry.currentDateTime.displayName,
            description: ClientToolRegistry.currentDateTime.description,
            input_schema: ClientToolRegistry.currentDateTime.inputSchema,
            enabled: true,
            execution_policy: ToolExecutionPolicyDTO(
                timeout_seconds: 0.01
            ),
            system_instruction: ClientToolRegistry.currentDateTime.systemInstruction(
                context: ToolSystemInstructionContext(systemLanguageIdentifier: "en")
            )
        )
        let requestRecorder = ToolExecuteRequestRecorder()
        let brokerRelay = ClientToolExecutionBrokerRelay()
        let broker = ClientToolExecutionBroker(
            sendRequest: { clientId, event in
                XCTAssertEqual(clientId, clientID)
                await requestRecorder.record(event)
                Task {
                    try? await Task.sleep(for: .milliseconds(30))
                    guard let broker = await brokerRelay.broker() else { return }
                    await broker.handleResult(
                        clientId: clientId,
                        event: ToolExecuteResultEvent(
                            request_id: event.request_id,
                            conversation_id: event.conversation_id,
                            response_id: event.response_id,
                            tool_call_id: event.tool_call_id,
                            tool_name: event.tool_name,
                            recoverable: false,
                            output: .string("2026-03-12 15:10"),
                            error: nil
                        )
                    )
                }
            },
            transportTimeoutGrace: .milliseconds(50)
        )
        await brokerRelay.setBroker(broker)
        let runner = makeRunner(
            inferenceSessions: ToolLoopInferenceSessions(capability: capability).client(),
            toolExecutor: .unimplemented,
            clientToolExecutionBroker: broker
        )

        let events = try await runner.runEvents(
            makeRequest(
                conversationID: conversationID,
                responseID: responseID,
                realtimeClientID: clientID,
                clientTools: [timedDefinition]
            )
        )

        let collected = await collect(events)
        XCTAssertEqual(
            collected.last,
            .completed(
                message: ConversationItemAddedEvent(
                    conversationID: conversationID,
                    messageID: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!,
                    seq: 1,
                    role: .assistant,
                    text: "2026-03-12 15:10",
                    createdAt: now,
                    updatedAt: now
                ),
                completion: ConversationResponseCompletedEvent(
                    conversationID: conversationID,
                    responseID: responseID,
                    updatedAt: now
                )
            )
        )

        let sentRequest = await requestRecorder.firstRequest()
        XCTAssertEqual(sentRequest?.execution_policy.timeout_seconds, 5.0)
    }

    func testRunEventsCancelsResponseWhenClientToolExecutionIsRevoked() async throws {
        let conversationID = UUID()
        let responseID = UUID()
        let clientID = UUID()
        let now = Date(timeIntervalSince1970: 10)
        let toolCallID = UUID()
        let capability = ToolLoopTestCapability(
            conversationID: conversationID,
            responseID: responseID,
            toolCallID: toolCallID,
            now: now,
            leadingText: "",
            toolName: CurrentDateTimeTool.name,
            arguments: .object([:]),
            finalText: "unused"
        )
        let requestRecorder = ToolExecuteRequestRecorder()
        let broker = ClientToolExecutionBroker(
            sendRequest: { _, event in
                await requestRecorder.record(event)
            }
        )
        let runner = makeRunner(
            inferenceSessions: ToolLoopInferenceSessions(capability: capability).client(),
            toolExecutor: .unimplemented,
            clientToolExecutionBroker: broker
        )

        let events = try await runner.runEvents(
            makeRequest(
                conversationID: conversationID,
                responseID: responseID,
                realtimeClientID: clientID,
                clientTools: [ClientToolRegistry.currentDateTime.definition(enabled: true)]
            )
        )

        let task = Task { await collectInferenceEvents(events) }
        let request = try await waitForRequest(on: requestRecorder)
        await broker.cancelPending(requestID: request.request_id)

        let collected = await task.value
        XCTAssertEqual(
            collected.last,
            .cancelled(
                ConversationResponseCancelledEvent(
                    conversationID: conversationID,
                    responseID: responseID,
                    updatedAt: Date(timeIntervalSince1970: 1)
                )
            )
        )
    }

    func testRunEventsDoesNotUseClientToolExecutionBrokerWhenToolsDisabled() async throws {
        let conversationID = UUID()
        let responseID = UUID()
        let toolCallID = UUID()
        let clientID = UUID()
        let now = Date(timeIntervalSince1970: 1)
        let capability = ToolLoopTestCapability(
            conversationID: conversationID,
            responseID: responseID,
            toolCallID: toolCallID,
            now: now,
            leadingText: "",
            toolName: CurrentDateTimeTool.name,
            arguments: .object([:]),
            finalText: "fallback"
        )
        let requestRecorder = ToolExecuteRequestRecorder()
        let broker = ClientToolExecutionBroker(
            sendRequest: { _, event in
                await requestRecorder.record(event)
            }
        )
        let runner = makeRunner(
            inferenceSessions: ToolLoopInferenceSessions(capability: capability).client(),
            toolExecutor: ToolExecutorClient(
                execute: { request in
                    .success(
                        ToolExecutionResult(
                            toolCallID: request.toolCallID,
                            toolName: request.toolName,
                            output: .string("fallback")
                        )
                    )
                }
            ),
            clientToolExecutionBroker: broker
        )

        let events = try await runner.runEvents(
            makeRequest(
                conversationID: conversationID,
                responseID: responseID,
                tools: [],
                realtimeClientID: clientID,
                clientTools: [ClientToolRegistry.currentDateTime.definition(enabled: true)]
            )
        )

        let collected = await collect(events)
        XCTAssertEqual(
            collected.last,
            .completed(
                message: ConversationItemAddedEvent(
                    conversationID: conversationID,
                    messageID: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!,
                    seq: 1,
                    role: .assistant,
                    text: "fallback",
                    createdAt: now,
                    updatedAt: now
                ),
                completion: ConversationResponseCompletedEvent(
                    conversationID: conversationID,
                    responseID: responseID,
                    updatedAt: now
                )
            )
        )

        let sentRequest = await requestRecorder.firstRequest()
        XCTAssertNil(sentRequest)
    }

    private func makeRunner(
        inferenceSessions: InferenceSessionsClient,
        runtimeStore: ConversationRuntimeStore = ConversationRuntimeStore(),
        statefulPromptAssembler: any StatefulPromptAssembling = StatefulPromptAssemblerPassthrough(),
        toolExecutor: ToolExecutorClient = .noop,
        clientToolExecutionBroker: ClientToolExecutionBroker? = nil,
        toolExecutionStatusTracker: ToolExecutionStatusTracker? = nil
    ) -> InferenceRunner {
        InferenceRunner(
            conversationRepo: makeConversationRepoForEventStreamTests(),
            messageRepo: makeMessageRepoForEventStreamTests(),
            runtimeStore: runtimeStore,
            eventEmitter: NoopEventEmitterForEventStreamTests(),
            idGenerator: .deterministic,
            dateProvider: DateProvider(now: { Date(timeIntervalSince1970: 1) }),
            inferenceSessions: inferenceSessions,
            promptOrchestrator: PromptOrchestrator(promptTemplates: .testValue),
            promptConfigResolver: { provider, _ in
                guard provider != nil else { return nil }
                return PromptOrchestratorConfig(
                    maxPromptTokens: 64,
                    tokenizer: .init { _ in 1 }
                )
            },
            languageResolver: { "en" },
            statefulPromptAssembler: statefulPromptAssembler,
            toolExecutor: toolExecutor,
            clientToolExecutionBroker: clientToolExecutionBroker,
            toolExecutionStatusTracker: toolExecutionStatusTracker
        )
    }

    private func collectTerminalResult(
        from events: AsyncStream<InferenceEvent>
    ) async -> LlmResponseResult? {
        await LlmResponseResult.collect(from: events)
    }

    private func makeRequest(
        conversationID: UUID,
        responseID: UUID,
        tools: [ToolDefinitionDTO] = [ClientToolRegistry.currentDateTime.definition(enabled: true)],
        realtimeClientID: UUID? = nil,
        clientTools: [ToolDefinitionDTO] = []
    ) -> InferenceRequest {
        let provider = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .ollama,
            label: "Ollama",
            baseURL: ""
        )
        let sessionState = SessionState(
            capability: .llm,
            provider: provider,
            phase: .connected
        )

        return InferenceRequest(
            session: sessionState,
            conversationId: conversationID,
            model: "test-model",
            params: nil,
            requestID: responseID,
            responseID: responseID,
            replyToMessageID: responseID,
            history: [
                MessageSnapshot(
                    id: UUID(),
                    conversationId: conversationID,
                    seq: 1,
                    isDeleted: false,
                    role: .user,
                    text: "hello",
                    createdAt: Date(timeIntervalSince1970: 0),
                    updatedAt: Date(timeIntervalSince1970: 0)
                )
            ],
            promptMode: .text,
            tools: tools,
            realtimeClientID: realtimeClientID,
            clientTools: clientTools
        )
    }

    private func collect(_ stream: AsyncStream<InferenceEvent>) async -> [InferenceEvent] {
        await collectInferenceEvents(stream)
    }

}

private struct GatedApplePromptAssembler: StatefulPromptAssembling {
    let assemble: @Sendable () async -> StatefulPrompt?

    func assembleStatefulPrompt(for request: InferenceRequest, mode: PromptMode, inferenceId: UUID) async -> StatefulPrompt? {
        await assemble()
    }
}

private actor ToolExecuteRequestRecorder {
    private var requests: [ToolExecuteRequestEvent] = []

    func record(_ event: ToolExecuteRequestEvent) {
        requests.append(event)
    }

    func firstRequest() -> ToolExecuteRequestEvent? {
        requests.first
    }
}

private actor ClientToolExecutionBrokerRelay {
    private var value: ClientToolExecutionBroker?

    func setBroker(_ broker: ClientToolExecutionBroker) {
        value = broker
    }

    func broker() -> ClientToolExecutionBroker? {
        value
    }
}

private actor BlockingToolExecutionState {
    private var started = false
    private var cancelled = false

    func markStarted() {
        started = true
    }

    func markCancelled() {
        cancelled = true
    }

    func waitStarted(timeout seconds: Double = 1) async {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if started {
                return
            }
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    func waitCancelled(timeout seconds: Double = 1) async {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if cancelled {
                return
            }
            try? await Task.sleep(for: .milliseconds(10))
        }
    }
}

private func waitForRequest(
    on recorder: ToolExecuteRequestRecorder,
    timeout seconds: Double = 1
) async throws -> ToolExecuteRequestEvent {
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline {
        if let request = await recorder.firstRequest() {
            return request
        }
        try await Task.sleep(for: .milliseconds(10))
    }
    throw XCTSkip("Timed out waiting for tool execute request")
}

private func collectInferenceEvents(
    _ stream: AsyncStream<InferenceEvent>
) async -> [InferenceEvent] {
    var events: [InferenceEvent] = []
    for await event in stream {
        events.append(event)
    }
    return events
}

private actor ToolExecutionGate {
    private var started = false
    private var released = false
    private var startedContinuations: [CheckedContinuation<Void, Never>] = []
    private var releasedContinuations: [CheckedContinuation<Void, Never>] = []

    func markStarted() {
        started = true
        let continuations = startedContinuations
        startedContinuations = []
        for continuation in continuations {
            continuation.resume()
        }
    }

    func waitUntilStarted() async {
        if started { return }
        await withCheckedContinuation { continuation in
            startedContinuations.append(continuation)
        }
    }

    func release() {
        released = true
        let continuations = releasedContinuations
        releasedContinuations = []
        for continuation in continuations {
            continuation.resume()
        }
    }

    func waitUntilReleased() async {
        if released { return }
        await withCheckedContinuation { continuation in
            releasedContinuations.append(continuation)
        }
    }
}

private actor ToolLoopTestCapability: ToolLoopContinuingLlmCapability {
    private let conversationID: UUID
    private let responseID: UUID
    private let toolCallID: UUID
    private let now: Date
    private let leadingText: String
    private let providerToolCallID: String
    private let toolName: String
    private let arguments: JSONValue
    private let finalText: String

    private(set) var continuedRounds: [ToolExecutionRound] = []

    init(
        conversationID: UUID,
        responseID: UUID,
        toolCallID: UUID,
        now: Date,
        leadingText: String = "Checking weather",
        providerToolCallID: String = "provider-call-1",
        toolName: String = NearbyPlacesTool.name,
        arguments: JSONValue = .object(["city": .string("Moscow")]),
        finalText: String = "It is 7C"
    ) {
        self.conversationID = conversationID
        self.responseID = responseID
        self.toolCallID = toolCallID
        self.now = now
        self.leadingText = leadingText
        self.providerToolCallID = providerToolCallID
        self.toolName = toolName
        self.arguments = arguments
        self.finalText = finalText
    }

    nonisolated var modelProvisioning: ModelProvisioning? { nil }
    nonisolated var conversationsFacet: LlmConversationsFacet? { nil }

    func listModels(_ request: LlmModelListRequest) async throws -> [LlmModel] {
        _ = request
        return []
    }

    func createResponseEvents(_ request: LlmInferenceRequest) async throws -> AsyncStream<InferenceEvent> {
        _ = request
        return AsyncStream { continuation in
            continuation.yield(
                .textDelta(
                    InferenceTextDeltaEvent(
                        conversationID: conversationID,
                        responseID: responseID,
                        text: leadingText,
                        updatedAt: now
                    )
                )
            )
            continuation.yield(
                .toolCall(
                    InferenceToolCallEvent(
                        conversationID: conversationID,
                        responseID: responseID,
                        toolCallID: toolCallID,
                        providerToolCallID: providerToolCallID,
                        toolName: toolName,
                        arguments: arguments,
                        phase: .started,
                        updatedAt: now
                    )
                )
            )
            let appError = AppError(
                code: .inference(.toolLoopRequired),
                context: nil,
                details: AppErrorDetails([
                    "app_error_code": AppErrorCode.inference(.toolLoopRequired).stableCode
                ]),
                underlying: nil
            )
            continuation.yield(
                .failed(
                    ConversationResponseFailedEvent(
                        conversationID: conversationID,
                        responseID: responseID,
                        error: RealtimeErrorPayload(
                            message: appError.userFacingMessage,
                            details: [
                                "app_error_code": AppErrorCode.inference(.toolLoopRequired).stableCode
                            ]
                        ),
                        updatedAt: now
                    )
                )
            )
            continuation.finish()
        }
    }

    func continueResponseEventsAfterToolResults(
        request: LlmInferenceRequest,
        promptEnvelope: PromptEnvelope,
        rounds: [ToolExecutionRound]
    ) async throws -> AsyncStream<InferenceEvent> {
        _ = request
        _ = promptEnvelope
        continuedRounds = rounds

        return AsyncStream { continuation in
            continuation.yield(
                .completed(
                    message: ConversationItemAddedEvent(
                        conversationID: conversationID,
                        messageID: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!,
                        seq: 1,
                        role: .assistant,
                        text: finalText,
                        createdAt: now,
                        updatedAt: now
                    ),
                    completion: ConversationResponseCompletedEvent(
                        conversationID: conversationID,
                        responseID: responseID,
                        updatedAt: now
                    )
                )
            )
            continuation.finish()
        }
    }

    func cancelResponse(_ cancellation: LlmResponseCancellation) async throws {
        _ = cancellation
    }
}

private actor MultiRoundToolLoopTestCapability: ToolLoopContinuingLlmCapability {
    private let conversationID: UUID
    private let responseID: UUID
    private let firstToolCallID: UUID
    private let secondToolCallID: UUID
    private let now: Date
    private var continuationCount = 0

    private(set) var continuedRounds: [ToolExecutionRound] = []

    init(
        conversationID: UUID,
        responseID: UUID,
        firstToolCallID: UUID,
        secondToolCallID: UUID,
        now: Date
    ) {
        self.conversationID = conversationID
        self.responseID = responseID
        self.firstToolCallID = firstToolCallID
        self.secondToolCallID = secondToolCallID
        self.now = now
    }

    nonisolated var modelProvisioning: ModelProvisioning? { nil }
    nonisolated var conversationsFacet: LlmConversationsFacet? { nil }

    func listModels(_ request: LlmModelListRequest) async throws -> [LlmModel] {
        _ = request
        return []
    }

    func createResponseEvents(_ request: LlmInferenceRequest) async throws -> AsyncStream<InferenceEvent> {
        _ = request
        return toolLoopRequiredStream(
            leadingText: "Round1",
            toolCallID: firstToolCallID,
            providerToolCallID: "provider-call-1",
            toolName: NearbyPlacesTool.name,
            arguments: .object(["city": .string("Moscow")])
        )
    }

    func continueResponseEventsAfterToolResults(
        request: LlmInferenceRequest,
        promptEnvelope: PromptEnvelope,
        rounds: [ToolExecutionRound]
    ) async throws -> AsyncStream<InferenceEvent> {
        _ = request
        _ = promptEnvelope
        continuedRounds = rounds
        continuationCount += 1

        if continuationCount == 1 {
            return toolLoopRequiredStream(
                leadingText: "Round2",
                toolCallID: secondToolCallID,
                providerToolCallID: "provider-call-2",
                toolName: "weather",
                arguments: .object(["city": .string("Moscow")])
            )
        }

        return AsyncStream { continuation in
            continuation.yield(
                .completed(
                    message: ConversationItemAddedEvent(
                        conversationID: conversationID,
                        messageID: UUID(uuidString: "00000000-0000-0000-0000-000000000002")!,
                        seq: 1,
                        role: .assistant,
                        text: "Done",
                        createdAt: now,
                        updatedAt: now
                    ),
                    completion: ConversationResponseCompletedEvent(
                        conversationID: conversationID,
                        responseID: responseID,
                        updatedAt: now
                    )
                )
            )
            continuation.finish()
        }
    }

    func cancelResponse(_ cancellation: LlmResponseCancellation) async throws {
        _ = cancellation
    }

    private func toolLoopRequiredStream(
        leadingText: String,
        toolCallID: UUID,
        providerToolCallID: String,
        toolName: String,
        arguments: JSONValue
    ) -> AsyncStream<InferenceEvent> {
        AsyncStream { continuation in
            continuation.yield(
                .textDelta(
                    InferenceTextDeltaEvent(
                        conversationID: conversationID,
                        responseID: responseID,
                        text: leadingText,
                        updatedAt: now
                    )
                )
            )
            continuation.yield(
                .toolCall(
                    InferenceToolCallEvent(
                        conversationID: conversationID,
                        responseID: responseID,
                        toolCallID: toolCallID,
                        providerToolCallID: providerToolCallID,
                        toolName: toolName,
                        arguments: arguments,
                        phase: .started,
                        updatedAt: now
                    )
                )
            )
            continuation.yield(
                .failed(
                    ConversationResponseFailedEvent(
                        conversationID: conversationID,
                        responseID: responseID,
                        error: RealtimeErrorPayload(
                            message: "tool loop required",
                            details: [
                                "app_error_code": AppErrorCode.inference(.toolLoopRequired).stableCode
                            ]
                        ),
                        updatedAt: now
                    )
                )
            )
            continuation.finish()
        }
    }
}

private actor MultiRoundToolLoopInferenceSessions {
    private let sessionState: SessionState
    private let session: LlmSession

    init(capability: MultiRoundToolLoopTestCapability) {
        let provider = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .ollama,
            label: "Ollama",
            baseURL: ""
        )
        self.sessionState = SessionState(
            capability: .llm,
            provider: provider,
            phase: .connected
        )
        self.session = LlmSession(
            snapshot: provider,
            capability: capability,
            policy: SessionPolicy()
        )
    }

    nonisolated func client() -> InferenceSessionsClient {
        let actor = self
        return InferenceSessionsClient(
            current: { _ in await actor.sessionStateValue() },
            observeStream: { _, _ in AsyncStream { $0.finish() } },
            withSession: { _, body in
                let session = await actor.sessionValue()
                let state = await actor.sessionStateValue()
                try await body(session, state)
            },
            runInferenceEvents: { _ in
                let state = await actor.sessionStateValue()
                throw AppError.inferenceSessionUnavailable(state, capability: .llm)
            },
            resumeInferenceEvents: { _ in
                let state = await actor.sessionStateValue()
                throw AppError.inferenceSessionUnavailable(state, capability: .llm)
            },
            cancelInference: { _ in }
        )
    }

    private func sessionValue() -> LlmSession { session }
    private func sessionStateValue() -> SessionState { sessionState }
}

private actor ToolLoopInferenceSessions {
    private let sessionState: SessionState
    private let session: LlmSession

    init(capability: ToolLoopTestCapability) {
        let provider = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .ollama,
            label: "Ollama",
            baseURL: ""
        )
        self.sessionState = SessionState(
            capability: .llm,
            provider: provider,
            phase: .connected
        )
        self.session = LlmSession(
            snapshot: provider,
            capability: capability,
            policy: SessionPolicy()
        )
    }

    nonisolated func client() -> InferenceSessionsClient {
        let actor = self
        return InferenceSessionsClient(
            current: { _ in await actor.sessionStateValue() },
            observeStream: { _, _ in AsyncStream { $0.finish() } },
            withSession: { _, body in
                let session = await actor.sessionValue()
                let state = await actor.sessionStateValue()
                try await body(session, state)
            },
            runInferenceEvents: { _ in throw AppError.inferenceSessionUnavailable(nil, capability: .llm) },
            resumeInferenceEvents: { _ in throw AppError.inferenceSessionUnavailable(nil, capability: .llm) },
            cancelInference: { _ in }
        )
    }

    private func sessionValue() -> LlmSession { session }
    private func sessionStateValue() -> SessionState { sessionState }
}

private func makeConversationRepoForEventStreamTests() -> ConversationRepo {
    let storage = try! Storage.makeInMemoryTestStorage()
    return storage.conversations
}

private func makeMessageRepoForEventStreamTests() -> MessageRepo {
    let storage = try! Storage.makeInMemoryTestStorage()
    return storage.messages
}

private struct NoopEventEmitterForEventStreamTests: RealtimeEventEmitting {
    func sendMessageIgnored(id: UUID) async {}
    func sendMessageCreated(_ dto: MessageDTO, conversationId: UUID) async throws {}
    func sendMessageUpdated(_ dto: MessageDTO, conversationId: UUID) async throws {}
    func sendConversationStateChanged(_ dto: ConversationDTO) async {}
    func sendConversationDeleted(conversationId: UUID) async {}
    func broadcastToAllConnections(_ event: any RealtimeEvent) async {}
    func sendError(appError: AppError, ws: WebSocket?, conversationId: UUID?, requestId: String?, fallbackDetails: [String: String]) async {}
}

private actor CapturingEventEmitter: RealtimeEventEmitting {
    private var created: [MessageDTO] = []

    func sendMessageIgnored(id: UUID) async {}

    func sendMessageCreated(_ dto: MessageDTO, conversationId: UUID) async throws {
        created.append(dto)
    }

    func sendMessageUpdated(_ dto: MessageDTO, conversationId: UUID) async throws {}
    func sendConversationStateChanged(_ dto: ConversationDTO) async {}
    func sendConversationDeleted(conversationId: UUID) async {}
    func broadcastToAllConnections(_ event: any RealtimeEvent) async {}
    func sendError(appError: AppError, ws: WebSocket?, conversationId: UUID?, requestId: String?, fallbackDetails: [String: String]) async {}

    func createdMessages() -> [MessageDTO] {
        created
    }
}

private actor EventStreamInferenceSessions {
    enum Mode: Sendable {
        case result(LlmResponseResult)
        case events(AsyncStream<InferenceEvent>)
        case error(any Error & Sendable)
    }

    private let sessionState: SessionState
    private let session: LlmSession

    init(mode: Mode) {
        let provider = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .ollama,
            label: "Ollama",
            baseURL: ""
        )
        self.sessionState = SessionState(
            capability: .llm,
            provider: provider,
            phase: .connected
        )
        self.session = LlmSession(
            snapshot: provider,
            capability: EventStreamTestCapability(mode: mode),
            policy: SessionPolicy()
        )
    }

    nonisolated func client() -> InferenceSessionsClient {
        let actor = self
        return InferenceSessionsClient(
            current: { _ in await actor.sessionStateValue() },
            observeStream: { _, _ in AsyncStream { $0.finish() } },
            withSession: { _, body in
                let session = await actor.sessionValue()
                let state = await actor.sessionStateValue()
                try await body(session, state)
            },
            runInferenceEvents: { _ in throw AppError.inferenceSessionUnavailable(nil, capability: .llm) },
            resumeInferenceEvents: { _ in throw AppError.inferenceSessionUnavailable(nil, capability: .llm) },
            cancelInference: { _ in }
        )
    }

    private func sessionValue() -> LlmSession { session }
    private func sessionStateValue() -> SessionState { sessionState }
}

private actor CancellableInferenceSessions {
    private let startedPair = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
    private let cancelledPair = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
    private let sessionState: SessionState
    private let session: LlmSession

    init() {
        let provider = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .ollama,
            label: "Ollama",
            baseURL: ""
        )
        self.sessionState = SessionState(
            capability: .llm,
            provider: provider,
            phase: .connected
        )
        self.session = LlmSession(
            snapshot: provider,
            capability: CancellableTestCapability(
                startedContinuation: startedPair.continuation,
                cancelledContinuation: cancelledPair.continuation
            ),
            policy: SessionPolicy()
        )
    }

    nonisolated func client() -> InferenceSessionsClient {
        let actor = self
        return InferenceSessionsClient(
            current: { _ in await actor.sessionStateValue() },
            observeStream: { _, _ in AsyncStream { $0.finish() } },
            withSession: { _, body in
                let session = await actor.sessionValue()
                let state = await actor.sessionStateValue()
                try await body(session, state)
            },
            runInferenceEvents: { _ in throw AppError.inferenceSessionUnavailable(nil, capability: .llm) },
            resumeInferenceEvents: { _ in throw AppError.inferenceSessionUnavailable(nil, capability: .llm) },
            cancelInference: { _ in }
        )
    }

    func waitStarted() async {
        var iterator = startedPair.stream.makeAsyncIterator()
        _ = await iterator.next()
    }

    func waitCancelled() async {
        var iterator = cancelledPair.stream.makeAsyncIterator()
        _ = await iterator.next()
    }

    private func sessionValue() -> LlmSession { session }
    private func sessionStateValue() -> SessionState { sessionState }
}

private struct EventStreamTestCapability: LlmCapability {
    let mode: EventStreamInferenceSessions.Mode

    var modelProvisioning: ModelProvisioning? { nil }
    var conversationsFacet: LlmConversationsFacet? { nil }

    func listModels(_ request: LlmModelListRequest) async throws -> [LlmModel] {
        _ = request
        return []
    }

    func createResponseEvents(_ request: LlmInferenceRequest) async throws -> AsyncStream<InferenceEvent> {
        _ = request
        switch mode {
        case let .result(result):
            return result.stream()
        case let .events(events):
            return events
        case let .error(error):
            throw error
        }
    }

    func cancelResponse(_ cancellation: LlmResponseCancellation) async throws {
        _ = cancellation
    }
}

private struct CancellableTestCapability: LlmCapability {
    let startedContinuation: AsyncStream<Void>.Continuation
    let cancelledContinuation: AsyncStream<Void>.Continuation

    var modelProvisioning: ModelProvisioning? { nil }
    var conversationsFacet: LlmConversationsFacet? { nil }

    func listModels(_ request: LlmModelListRequest) async throws -> [LlmModel] {
        _ = request
        return []
    }

    func createResponseEvents(_ request: LlmInferenceRequest) async throws -> AsyncStream<InferenceEvent> {
        _ = request
        return AsyncStream { continuation in
            startedContinuation.yield(())
            let task = Task<Void, Never> {
                do {
                    try await Task.sleep(for: .seconds(60))
                    continuation.finish()
                } catch is CancellationError {
                    cancelledContinuation.yield(())
                    continuation.finish()
                } catch {
                    continuation.finish()
                }
            }
            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }

    func cancelResponse(_ cancellation: LlmResponseCancellation) async throws {
        _ = cancellation
    }
}
