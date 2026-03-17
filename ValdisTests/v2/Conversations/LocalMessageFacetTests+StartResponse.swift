import XCTest
import Vapor
@testable import Valdis

extension LocalMessageFacetTests {
    func testStartResponseRequiresModel() async throws {
        let storage = try Valdis.Storage.makeInMemoryTestStorage()
        let facet = LocalMessageFacet(
            conversationRepo: storage.conversations,
            messageRepo: storage.messages,
            inferenceRunner: InferenceRunnerStub(),
            eventEmitter: TestEventEmitter(),
            runtimeStore: ConversationRuntimeStore(),
            dateProvider: DateProvider(now: { localFacetFixedDate }),
            locationAuthorization: .testValue
        )

        let request = LocalMessageRequest(
            session: nil,
            conversationID: UUID(),
            items: [],
            model: nil,
            params: nil,
            source: .ui
        )

        do {
            try await facet.startResponse(request)
            XCTFail("Expected missing model error")
        } catch {
            XCTAssertEqual((error as? AppError)?.code, .inference(.modelSelectionMissing))
        }
    }

    func testStartResponsePropagatesAppErrorFromInferenceSessions() async throws {
        let storage = try Valdis.Storage.makeInMemoryTestStorage()
        let conversationRepo = storage.conversations
        let messageRepo = storage.messages
        let eventEmitter = TestEventEmitter()
        let facet = LocalMessageFacet(
            conversationRepo: conversationRepo,
            messageRepo: messageRepo,
            inferenceRunner: InferenceRunnerStub(),
            eventEmitter: eventEmitter,
            runtimeStore: ConversationRuntimeStore(),
            dateProvider: DateProvider(now: { localFacetFixedDate }),
            inferenceSessions: InferenceSessionsClient(
                current: { _ in nil },
                observeStream: { _, _ in AsyncStream { $0.finish() } },
                withSession: { _, _ in
                    throw AppError(code: .provider(.appleIntelligenceUnavailable))
                },
                cancelInference: { _ in }
            ),
            locationAuthorization: .testValue
        )

        let conversationID = UUID()
        try await conversationRepo.upsert(
            ConversationSnapshot(
                id: conversationID,
                title: "Chat",
                createdAt: localFacetFixedDate,
                lastActivityAt: localFacetFixedDate,
                state: .idle
            )
        )

        let request = LocalMessageRequest(
            session: nil,
            conversationID: conversationID,
            items: [],
            model: "apple.foundation",
            params: nil,
            source: .ui,
            requestID: UUID(),
            responseID: UUID()
        )

        do {
            try await facet.startResponse(request)
            XCTFail("Expected provider availability error")
        } catch {
            XCTAssertEqual((error as? AppError)?.code, .provider(.appleIntelligenceUnavailable))
        }
    }

    func testStartResponseDoesNotBroadcastConversationErrorForRealtimeInferenceRunFailure() async throws {
        let storage = try Valdis.Storage.makeInMemoryTestStorage()
        let conversationRepo = storage.conversations
        let messageRepo = storage.messages
        let eventEmitter = TestEventEmitter()
        let appError = AppError(code: .provider(.operationFailed))
        let facet = LocalMessageFacet(
            conversationRepo: conversationRepo,
            messageRepo: messageRepo,
            inferenceRunner: ThrowingInferenceRunner(error: appError),
            eventEmitter: eventEmitter,
            runtimeStore: ConversationRuntimeStore(),
            dateProvider: DateProvider(now: { localFacetFixedDate }),
            inferenceSessions: makeInferenceSessionsStub(session: makeSessionState(provider: makeProviderSnapshot())),
            locationAuthorization: .testValue
        )

        let conversationID = UUID()
        try await conversationRepo.upsert(
            ConversationSnapshot(
                id: conversationID,
                title: "Chat",
                createdAt: localFacetFixedDate,
                lastActivityAt: localFacetFixedDate,
                state: .idle
            )
        )

        let request = LocalMessageRequest(
            session: nil,
            conversationID: conversationID,
            items: [],
            model: "llama",
            params: nil,
            source: .realtime,
            requestID: UUID(),
            responseID: UUID()
        )

        do {
            try await facet.startResponse(request)
            XCTFail("Expected inference run failure")
        } catch {
            XCTAssertEqual((error as? AppError)?.code, .provider(.operationFailed))
        }

        let snapshot = try await conversationRepo.snapshot(conversationID)
        let errors = await eventEmitter.errors
        let stateChanges = await eventEmitter.stateChanges
        XCTAssertEqual(snapshot?.state, .error)
        XCTAssertEqual(snapshot?.lastErrorMessage, appError.userFacingMessage)
        XCTAssertTrue(errors.isEmpty)
        XCTAssertEqual(stateChanges.count, 2)
        XCTAssertEqual(stateChanges.last?.state, .error)
    }

    func testStartResponseEmitsSingleConversationErrorForUiInferenceRunFailure() async throws {
        let storage = try Valdis.Storage.makeInMemoryTestStorage()
        let conversationRepo = storage.conversations
        let messageRepo = storage.messages
        let eventEmitter = TestEventEmitter()
        let appError = AppError(code: .provider(.operationFailed))
        let facet = LocalMessageFacet(
            conversationRepo: conversationRepo,
            messageRepo: messageRepo,
            inferenceRunner: ThrowingInferenceRunner(error: appError),
            eventEmitter: eventEmitter,
            runtimeStore: ConversationRuntimeStore(),
            dateProvider: DateProvider(now: { localFacetFixedDate }),
            inferenceSessions: makeInferenceSessionsStub(session: makeSessionState(provider: makeProviderSnapshot())),
            locationAuthorization: .testValue
        )

        let conversationID = UUID()
        try await conversationRepo.upsert(
            ConversationSnapshot(
                id: conversationID,
                title: "Chat",
                createdAt: localFacetFixedDate,
                lastActivityAt: localFacetFixedDate,
                state: .idle
            )
        )

        let request = LocalMessageRequest(
            session: nil,
            conversationID: conversationID,
            items: [],
            model: "llama",
            params: nil,
            source: .ui,
            requestID: UUID(),
            responseID: UUID()
        )

        do {
            try await facet.startResponse(request)
            XCTFail("Expected inference run failure")
        } catch {
            XCTAssertEqual((error as? AppError)?.code, .provider(.operationFailed))
        }

        let snapshot = try await conversationRepo.snapshot(conversationID)
        let errors = await eventEmitter.errors
        let stateChanges = await eventEmitter.stateChanges
        XCTAssertEqual(snapshot?.state, .error)
        XCTAssertEqual(snapshot?.lastErrorMessage, appError.userFacingMessage)
        XCTAssertTrue(errors.isEmpty)
        XCTAssertEqual(stateChanges.count, 2)
        XCTAssertEqual(stateChanges.last?.state, .error)
    }

    func testStartResponseRunsInferenceAfterIngest() async throws {
        let storage = try Valdis.Storage.makeInMemoryTestStorage()
        let conversationRepo = storage.conversations
        let messageRepo = storage.messages
        let eventEmitter = TestEventEmitter()
        let runner = InferenceRunnerStub()
        let runtimeStore = ConversationRuntimeStore()
        let provider = makeProviderSnapshot()
        let session = makeSessionState(provider: provider)
        let facet = LocalMessageFacet(
            conversationRepo: conversationRepo,
            messageRepo: messageRepo,
            inferenceRunner: runner,
            eventEmitter: eventEmitter,
            runtimeStore: runtimeStore,
            dateProvider: DateProvider(now: { localFacetFixedDate }),
            inferenceSessions: makeInferenceSessionsStub(session: session),
            locationAuthorization: .testValue
        )

        let conversationID = UUID()
        let messageID = UUID()
        let ingestRequest = LocalMessageRequest(
            session: session,
            conversationID: conversationID,
            items: [.init(text: "Hello", id: messageID)],
            model: nil,
            params: nil,
            source: .ui
        )
        try await facet.ingest(ingestRequest)

        let responseParams = LLMParams(maxPromptTokens: 8)
        let startRequest = LocalMessageRequest(
            session: session,
            conversationID: conversationID,
            items: [],
            model: "llama",
            params: responseParams,
            source: .ui,
            replyTo: messageID,
            requestID: UUID(),
            responseID: UUID()
        )

        try await facet.startResponse(startRequest)

        let snapshot = try await conversationRepo.snapshot(conversationID)
        XCTAssertEqual(snapshot?.state, .streaming)

        let recorded = await runner.recordedRequests()
        XCTAssertEqual(recorded.count, 1)
        XCTAssertEqual(recorded.first?.model, "llama")
        XCTAssertEqual(recorded.first?.params, responseParams)
        XCTAssertEqual(recorded.first?.requestID, startRequest.requestID)
        XCTAssertEqual(recorded.first?.responseID, startRequest.responseID)
        XCTAssertEqual(recorded.first?.replyToMessageID, messageID)
        XCTAssertEqual(recorded.first?.session, session)

        let states = await eventEmitter.stateChanges
        XCTAssertTrue(states.contains { $0.state == .streaming })
    }

    func testStartResponseConsumesExecutionStreamThroughLifecycleHandler() async throws {
        let storage = try Valdis.Storage.makeInMemoryTestStorage()
        let conversationRepo = storage.conversations
        let messageRepo = storage.messages
        let eventEmitter = TestEventEmitter()
        let runtimeStore = ConversationRuntimeStore()
        let provider = makeProviderSnapshot()
        let session = makeSessionState(provider: provider)
        let conversationID = UUID()
        let messageID = UUID()
        let responseID = UUID()
        let now = localFacetFixedDate
        let runner = InferenceRunnerStub(
            events: [
                .completed(
                    message: ConversationItemAddedEvent(
                        conversationID: conversationID,
                        messageID: UUID(),
                        seq: 1,
                        role: .assistant,
                        text: "answer",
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
        let facet = LocalMessageFacet(
            conversationRepo: conversationRepo,
            messageRepo: messageRepo,
            inferenceRunner: runner,
            eventEmitter: eventEmitter,
            runtimeStore: runtimeStore,
            dateProvider: DateProvider(now: { localFacetFixedDate }),
            inferenceSessions: makeInferenceSessionsStub(session: session),
            locationAuthorization: .testValue
        )

        let ingestRequest = LocalMessageRequest(
            session: session,
            conversationID: conversationID,
            items: [.init(text: "Hello", id: messageID)],
            model: nil,
            params: nil,
            source: .ui
        )
        try await facet.ingest(ingestRequest)

        let startRequest = LocalMessageRequest(
            session: session,
            conversationID: conversationID,
            items: [],
            model: "llama",
            params: nil,
            source: .ui,
            replyTo: messageID,
            requestID: responseID,
            responseID: responseID
        )

        try await facet.startResponse(startRequest)

        let messages = try await messageRepo.orderedMessages(
            conversationId: conversationID,
            tailLimit: 20,
            includeLatestSummary: true
        )
        XCTAssertTrue(messages.contains { $0.role == .assistant && $0.text == "answer" })

        let snapshot = try await conversationRepo.snapshot(conversationID)
        XCTAssertEqual(snapshot?.state, .idle)
    }

    func testStartResponseMergesRealtimeClientAndLocalToolsInFacet() async throws {
        let storage = try Valdis.Storage.makeInMemoryTestStorage()
        let conversationRepo = storage.conversations
        let messageRepo = storage.messages
        let eventEmitter = TestEventEmitter()
        let runner = InferenceRunnerStub()
        let runtimeStore = ConversationRuntimeStore()
        let provider = makeProviderSnapshot()
        let session = makeSessionState(provider: provider)
        let defaults = UserDefaultsService(suiteName: "LocalMessageFacetTests.tools.\(UUID().uuidString)")
        defaults.set(true, forKey: .useTools)
        defaults.set(["nearby_places"], forKey: .enabledLocalTools)

        let facet = LocalMessageFacet(
            conversationRepo: conversationRepo,
            messageRepo: messageRepo,
            inferenceRunner: runner,
            eventEmitter: eventEmitter,
            runtimeStore: runtimeStore,
            dateProvider: DateProvider(now: { localFacetFixedDate }),
            inferenceSessions: makeInferenceSessionsStub(session: session),
            defaults: defaults,
            locationAuthorization: .testValue
        )

        let conversationID = UUID()
        let messageID = UUID()
        let ingestRequest = LocalMessageRequest(
            session: session,
            conversationID: conversationID,
            items: [.init(text: "Hello", id: messageID)],
            model: nil,
            params: nil,
            source: .realtime
        )
        try await facet.ingest(ingestRequest)

        let clientTool = ToolDefinitionDTO(
            id: "weather",
            name: "weather",
            display_name: "Weather",
            description: "Returns the current weather.",
            input_schema: .object([
                "type": .string("object"),
                "properties": .object([:]),
                "additionalProperties": .bool(false)
            ]),
            enabled: true
        )
        let startRequest = LocalMessageRequest(
            session: session,
            conversationID: conversationID,
            items: [],
            model: "llama",
            params: nil,
            source: .realtime,
            replyTo: messageID,
            requestID: UUID(),
            responseID: UUID(),
            toolsEnabled: true,
            tools: [clientTool],
            useServerTools: true
        )

        try await facet.startResponse(startRequest)

        let recorded = await runner.recordedRequests()
        XCTAssertEqual(recorded.count, 1)
        XCTAssertEqual(Set(recorded[0].tools.map(\.name)), Set(["weather", NearbyPlacesTool.name]))
    }

    func testStartResponseDoesNotMergeRealtimeServerDeviceOnlyTool() async throws {
        let storage = try Valdis.Storage.makeInMemoryTestStorage()
        let conversationRepo = storage.conversations
        let messageRepo = storage.messages
        let eventEmitter = TestEventEmitter()
        let runner = InferenceRunnerStub()
        let runtimeStore = ConversationRuntimeStore()
        let provider = makeProviderSnapshot()
        let session = makeSessionState(provider: provider)
        let defaults = UserDefaultsService(suiteName: "LocalMessageFacetTests.realtimeDeviceOnly.\(UUID().uuidString)")
        defaults.set(true, forKey: .useTools)
        defaults.set([CurrentDateTimeTool.id], forKey: .enabledLocalTools)

        let facet = LocalMessageFacet(
            conversationRepo: conversationRepo,
            messageRepo: messageRepo,
            inferenceRunner: runner,
            eventEmitter: eventEmitter,
            runtimeStore: runtimeStore,
            dateProvider: DateProvider(now: { localFacetFixedDate }),
            inferenceSessions: makeInferenceSessionsStub(session: session),
            toolCatalog: .testSnapshot([ClientToolRegistry.currentDateTime.definition(enabled: true)]),
            defaults: defaults
        )

        let conversationID = UUID()
        let messageID = UUID()
        try await facet.ingest(
            LocalMessageRequest(
                session: session,
                conversationID: conversationID,
                items: [.init(text: "Hello", id: messageID)],
                model: nil,
                params: nil,
                source: .realtime
            )
        )

        let startRequest = LocalMessageRequest(
            session: session,
            conversationID: conversationID,
            items: [],
            model: "llama",
            params: nil,
            source: .realtime,
            replyTo: messageID,
            requestID: UUID(),
            responseID: UUID(),
            toolsEnabled: true,
            tools: [],
            useServerTools: true
        )

        try await facet.startResponse(startRequest)

        let recorded = await runner.recordedRequests()
        XCTAssertEqual(recorded.count, 1)
        XCTAssertFalse(recorded[0].tools.contains(where: { $0.name == CurrentDateTimeTool.name }))
    }

    func testStartResponseMergesRealtimeServerNonDeviceTool() async throws {
        let storage = try Valdis.Storage.makeInMemoryTestStorage()
        let conversationRepo = storage.conversations
        let messageRepo = storage.messages
        let eventEmitter = TestEventEmitter()
        let runner = InferenceRunnerStub()
        let runtimeStore = ConversationRuntimeStore()
        let provider = makeProviderSnapshot()
        let session = makeSessionState(provider: provider)
        let defaults = UserDefaultsService(suiteName: "LocalMessageFacetTests.realtimeNonDevice.\(UUID().uuidString)")
        defaults.set(true, forKey: .useTools)
        defaults.set(["weather"], forKey: .enabledLocalTools)

        let serverWeatherTool = makeCustomToolDefinition(id: "weather", name: "weather", enabled: true)
        let facet = LocalMessageFacet(
            conversationRepo: conversationRepo,
            messageRepo: messageRepo,
            inferenceRunner: runner,
            eventEmitter: eventEmitter,
            runtimeStore: runtimeStore,
            dateProvider: DateProvider(now: { localFacetFixedDate }),
            inferenceSessions: makeInferenceSessionsStub(session: session),
            toolCatalog: .testSnapshot([serverWeatherTool]),
            defaults: defaults
        )

        let conversationID = UUID()
        let messageID = UUID()
        try await facet.ingest(
            LocalMessageRequest(
                session: session,
                conversationID: conversationID,
                items: [.init(text: "Hello", id: messageID)],
                model: nil,
                params: nil,
                source: .realtime
            )
        )

        let startRequest = LocalMessageRequest(
            session: session,
            conversationID: conversationID,
            items: [],
            model: "llama",
            params: nil,
            source: .realtime,
            replyTo: messageID,
            requestID: UUID(),
            responseID: UUID(),
            toolsEnabled: true,
            tools: [],
            useServerTools: true
        )

        try await facet.startResponse(startRequest)

        let recorded = await runner.recordedRequests()
        XCTAssertEqual(recorded.count, 1)
        XCTAssertEqual(recorded[0].tools.map(\.name), ["weather"])
    }

    func testStartResponseIncludesDeviceOnlyToolForLocalFlow() async throws {
        let storage = try Valdis.Storage.makeInMemoryTestStorage()
        let conversationRepo = storage.conversations
        let messageRepo = storage.messages
        let eventEmitter = TestEventEmitter()
        let runner = InferenceRunnerStub()
        let runtimeStore = ConversationRuntimeStore()
        let provider = makeProviderSnapshot()
        let session = makeSessionState(provider: provider)
        let defaults = UserDefaultsService(suiteName: "LocalMessageFacetTests.localDeviceOnly.\(UUID().uuidString)")
        defaults.set(true, forKey: .useTools)
        defaults.set([CurrentDateTimeTool.id], forKey: .enabledLocalTools)

        let facet = LocalMessageFacet(
            conversationRepo: conversationRepo,
            messageRepo: messageRepo,
            inferenceRunner: runner,
            eventEmitter: eventEmitter,
            runtimeStore: runtimeStore,
            dateProvider: DateProvider(now: { localFacetFixedDate }),
            inferenceSessions: makeInferenceSessionsStub(session: session),
            toolCatalog: .testSnapshot([ClientToolRegistry.currentDateTime.definition(enabled: true)]),
            defaults: defaults
        )

        let conversationID = UUID()
        let messageID = UUID()
        try await facet.ingest(
            LocalMessageRequest(
                session: session,
                conversationID: conversationID,
                items: [.init(text: "Hello", id: messageID)],
                model: nil,
                params: nil,
                source: .ui
            )
        )

        let startRequest = LocalMessageRequest(
            session: session,
            conversationID: conversationID,
            items: [],
            model: "llama",
            params: nil,
            source: .ui,
            replyTo: messageID,
            requestID: UUID(),
            responseID: UUID()
        )

        try await facet.startResponse(startRequest)

        let recorded = await runner.recordedRequests()
        XCTAssertEqual(recorded.count, 1)
        XCTAssertEqual(recorded[0].tools.map(\.name), [CurrentDateTimeTool.name])
    }

    func testStartResponseSuppressesServerCurrentDateTimeWhenClientAdvertisesItDisabled() async throws {
        let storage = try Valdis.Storage.makeInMemoryTestStorage()
        let conversationRepo = storage.conversations
        let messageRepo = storage.messages
        let eventEmitter = TestEventEmitter()
        let runner = InferenceRunnerStub()
        let runtimeStore = ConversationRuntimeStore()
        let provider = makeProviderSnapshot()
        let session = makeSessionState(provider: provider)
        let defaults = UserDefaultsService(suiteName: "LocalMessageFacetTests.disabledClientDateTime.\(UUID().uuidString)")
        defaults.set(true, forKey: .useTools)
        defaults.set(["nearby_places", "current_date_time"], forKey: .enabledLocalTools)

        let facet = LocalMessageFacet(
            conversationRepo: conversationRepo,
            messageRepo: messageRepo,
            inferenceRunner: runner,
            eventEmitter: eventEmitter,
            runtimeStore: runtimeStore,
            dateProvider: DateProvider(now: { localFacetFixedDate }),
            inferenceSessions: makeInferenceSessionsStub(session: session),
            defaults: defaults,
            locationAuthorization: .testValue
        )

        let conversationID = UUID()
        let messageID = UUID()
        let ingestRequest = LocalMessageRequest(
            session: session,
            conversationID: conversationID,
            items: [.init(text: "Hello", id: messageID)],
            model: nil,
            params: nil,
            source: .realtime
        )
        try await facet.ingest(ingestRequest)

        let disabledDateTimeTool = ToolDefinitionDTO(
            id: "current_date_time",
            name: CurrentDateTimeTool.name,
            display_name: "Date and Time",
            description: "Returns the current local date and time.",
            input_schema: .object([
                "type": .string("object"),
                "properties": .object([:]),
                "additionalProperties": .bool(false)
            ]),
            enabled: false
        )
        let clientTool = ToolDefinitionDTO(
            id: "weather",
            name: "weather",
            display_name: "Weather",
            description: "Returns the current weather.",
            input_schema: .object([
                "type": .string("object"),
                "properties": .object([:]),
                "additionalProperties": .bool(false)
            ]),
            enabled: true
        )
        let startRequest = LocalMessageRequest(
            session: session,
            conversationID: conversationID,
            items: [],
            model: "llama",
            params: nil,
            source: .realtime,
            replyTo: messageID,
            requestID: UUID(),
            responseID: UUID(),
            toolsEnabled: true,
            tools: [disabledDateTimeTool, clientTool],
            useServerTools: true
        )

        try await facet.startResponse(startRequest)

        let recorded = await runner.recordedRequests()
        XCTAssertEqual(recorded.count, 1)
        XCTAssertEqual(Set(recorded[0].tools.map(\.name)), Set(["weather", NearbyPlacesTool.name]))
        XCTAssertFalse(recorded[0].tools.contains(where: { $0.name == CurrentDateTimeTool.name }))
    }

    func testStartResponseSuppressesLocationWhenPermissionDenied() async throws {
        let storage = try Valdis.Storage.makeInMemoryTestStorage()
        let conversationRepo = storage.conversations
        let messageRepo = storage.messages
        let eventEmitter = TestEventEmitter()
        let runner = InferenceRunnerStub()
        let runtimeStore = ConversationRuntimeStore()
        let provider = makeProviderSnapshot()
        let session = makeSessionState(provider: provider)
        let defaults = UserDefaultsService(suiteName: "LocalMessageFacetTests.locationDenied.\(UUID().uuidString)")
        defaults.set(true, forKey: .useTools)
        defaults.set(["nearby_places"], forKey: .enabledLocalTools)

        let facet = LocalMessageFacet(
            conversationRepo: conversationRepo,
            messageRepo: messageRepo,
            inferenceRunner: runner,
            eventEmitter: eventEmitter,
            runtimeStore: runtimeStore,
            dateProvider: DateProvider(now: { localFacetFixedDate }),
            inferenceSessions: makeInferenceSessionsStub(session: session),
            defaults: defaults,
            locationAuthorization: LocationAuthorizationClient(
                current: { .denied },
                observe: {
                    AsyncStream { continuation in
                        continuation.yield(.denied)
                        continuation.finish()
                    }
                },
                requestAuthorization: {}
            )
        )

        let conversationID = UUID()
        let messageID = UUID()
        let ingestRequest = LocalMessageRequest(
            session: session,
            conversationID: conversationID,
            items: [.init(text: "Hello", id: messageID)],
            model: nil,
            params: nil,
            source: .ui
        )
        try await facet.ingest(ingestRequest)

        let startRequest = LocalMessageRequest(
            session: session,
            conversationID: conversationID,
            items: [],
            model: "llama",
            params: nil,
            source: .ui,
            replyTo: messageID,
            requestID: UUID(),
            responseID: UUID()
        )

        try await facet.startResponse(startRequest)

        let recorded = await runner.recordedRequests()
        XCTAssertEqual(recorded.count, 1)
        XCTAssertFalse(recorded[0].tools.contains(where: { $0.name == NearbyPlacesTool.name }))
    }

    func testStartResponseSuppressesOnlyServerToolsWhenHostToolsDisabled() async throws {
        let storage = try Valdis.Storage.makeInMemoryTestStorage()
        let conversationRepo = storage.conversations
        let messageRepo = storage.messages
        let eventEmitter = TestEventEmitter()
        let runner = InferenceRunnerStub()
        let runtimeStore = ConversationRuntimeStore()
        let provider = makeProviderSnapshot()
        let session = makeSessionState(provider: provider)
        let defaults = UserDefaultsService(suiteName: "LocalMessageFacetTests.hostToolsDisabled.\(UUID().uuidString)")
        defaults.set(false, forKey: .useTools)
        defaults.set(["nearby_places"], forKey: .enabledLocalTools)

        let facet = LocalMessageFacet(
            conversationRepo: conversationRepo,
            messageRepo: messageRepo,
            inferenceRunner: runner,
            eventEmitter: eventEmitter,
            runtimeStore: runtimeStore,
            dateProvider: DateProvider(now: { localFacetFixedDate }),
            inferenceSessions: makeInferenceSessionsStub(session: session),
            defaults: defaults,
            locationAuthorization: .testValue
        )

        let conversationID = UUID()
        let messageID = UUID()
        let ingestRequest = LocalMessageRequest(
            session: session,
            conversationID: conversationID,
            items: [.init(text: "Hello", id: messageID)],
            model: nil,
            params: nil,
            source: .realtime
        )
        try await facet.ingest(ingestRequest)

        let clientTool = ToolDefinitionDTO(
            id: "weather",
            name: "weather",
            display_name: "Weather",
            description: "Returns the current weather.",
            input_schema: .object([
                "type": .string("object"),
                "properties": .object([:]),
                "additionalProperties": .bool(false)
            ]),
            enabled: true
        )
        let startRequest = LocalMessageRequest(
            session: session,
            conversationID: conversationID,
            items: [],
            model: "llama",
            params: nil,
            source: .realtime,
            replyTo: messageID,
            requestID: UUID(),
            responseID: UUID(),
            toolsEnabled: true,
            tools: [clientTool],
            useServerTools: true
        )

        try await facet.startResponse(startRequest)

        let recorded = await runner.recordedRequests()
        XCTAssertEqual(recorded.count, 1)
        XCTAssertEqual(recorded[0].tools, [clientTool])
    }

    func testStartResponseClearsStatefulSessionWhenToolCatalogChanges() async throws {
        final class DummyStatefulSession: StatefulSession, @unchecked Sendable {}

        let storage = try Valdis.Storage.makeInMemoryTestStorage()
        let conversationRepo = storage.conversations
        let messageRepo = storage.messages
        let eventEmitter = TestEventEmitter()
        let runner = InferenceRunnerStub()
        let runtimeStore = ConversationRuntimeStore()
        let provider = makeProviderSnapshot()
        let session = makeSessionState(provider: provider)
        let defaults = UserDefaultsService(suiteName: "LocalMessageFacetTests.toolRefresh.\(UUID().uuidString)")
        defaults.set(true, forKey: .useTools)
        defaults.set(["nearby_places"], forKey: .enabledLocalTools)

        let facet = LocalMessageFacet(
            conversationRepo: conversationRepo,
            messageRepo: messageRepo,
            inferenceRunner: runner,
            eventEmitter: eventEmitter,
            runtimeStore: runtimeStore,
            dateProvider: DateProvider(now: { localFacetFixedDate }),
            inferenceSessions: makeInferenceSessionsStub(session: session),
            defaults: defaults,
            locationAuthorization: .testValue
        )

        let conversationID = UUID()
        let messageID = UUID()
        let ingestRequest = LocalMessageRequest(
            session: session,
            conversationID: conversationID,
            items: [.init(text: "Hello", id: messageID)],
            model: nil,
            params: nil,
            source: .ui
        )
        try await facet.ingest(ingestRequest)

        let firstRequest = LocalMessageRequest(
            session: session,
            conversationID: conversationID,
            items: [],
            model: "llama",
            params: nil,
            source: .ui,
            replyTo: messageID,
            requestID: UUID(),
            responseID: UUID()
        )
        try await facet.startResponse(firstRequest)

        await runtimeStore.setConversationSession(DummyStatefulSession(), for: conversationID)
        defaults.set([], forKey: .enabledLocalTools)

        let secondRequest = LocalMessageRequest(
            session: session,
            conversationID: conversationID,
            items: [],
            model: "llama",
            params: nil,
            source: .ui,
            replyTo: messageID,
            requestID: UUID(),
            responseID: UUID()
        )
        try await facet.startResponse(secondRequest)

        let statefulSession = await runtimeStore.existingConversationSession(for: conversationID)
        XCTAssertNil(statefulSession)
    }


    func testStartResponseCompletesWithoutDisconnectHooks() async throws {
        let storage = try Valdis.Storage.makeInMemoryTestStorage()
        let conversationRepo = storage.conversations
        let messageRepo = storage.messages
        let eventEmitter = TestEventEmitter()
        let runner = InferenceRunnerStub()
        let runtimeStore = ConversationRuntimeStore()
        let provider = makeProviderSnapshot()
        let session = makeSessionState(provider: provider)
        let inferenceSessions = InferenceSessionsClient(
            current: { capability in
                capability == .llm ? session : nil
            },
            observeStream: { _, _ in AsyncStream { $0.finish() } },
            withSession: { capability, body in
                guard capability == .llm else { return }
                let testSession = makeTestLlmSession(for: session)
                try await body(testSession, session)
            },
            runInferenceEvents: { command in
                AsyncStream { continuation in
                    continuation.yield(
                        .cancelled(
                            ConversationResponseCancelledEvent(
                                conversationID: command.request.conversationID,
                                responseID: command.request.responseID,
                                updatedAt: Date()
                            )
                        )
                    )
                    continuation.finish()
                }
            },
            resumeInferenceEvents: { command in
                AsyncStream { continuation in
                    continuation.yield(
                        .cancelled(
                            ConversationResponseCancelledEvent(
                                conversationID: command.request.conversationID,
                                responseID: command.request.responseID,
                                updatedAt: Date()
                            )
                        )
                    )
                    continuation.finish()
                }
            },
            cancelInference: { _ in }
        )

        let facet = LocalMessageFacet(
            conversationRepo: conversationRepo,
            messageRepo: messageRepo,
            inferenceRunner: runner,
            eventEmitter: eventEmitter,
            runtimeStore: runtimeStore,
            dateProvider: DateProvider(now: { localFacetFixedDate }),
            inferenceSessions: inferenceSessions,
            locationAuthorization: .testValue
        )

        let conversationID = UUID()
        let messageID = UUID()
        let ingestRequest = LocalMessageRequest(
            session: session,
            conversationID: conversationID,
            items: [.init(text: "Hello", id: messageID)],
            model: nil,
            params: nil,
            source: .realtime
        )
        try await facet.ingest(ingestRequest)

        let startRequest = LocalMessageRequest(
            session: session,
            conversationID: conversationID,
            items: [],
            model: "llama",
            params: nil,
            source: .realtime,
            replyTo: messageID,
            requestID: UUID(),
            responseID: UUID()
        )

        try await facet.startResponse(startRequest)

        let streamingSnapshot = try await conversationRepo.snapshot(conversationID)
        XCTAssertEqual(streamingSnapshot?.state, .streaming)
        let hasActive = await runtimeStore.hasActiveInference(for: conversationID)
        XCTAssertFalse(hasActive)
    }

    func testStartResponseRecoversAfterSessionReconnect() async throws {
        let storage = try Valdis.Storage.makeInMemoryTestStorage()
        let conversationRepo = storage.conversations
        let messageRepo = storage.messages
        let eventEmitter = TestEventEmitter()
        let runner = InferenceRunnerStub()
        let runtimeStore = ConversationRuntimeStore()
        let provider = makeProviderSnapshot()
        let reconnectState = makeSessionState(provider: provider)
        let leaseSource = ReconnectLeaseSource(
            states: [reconnectState],
            failures: 1
        )

        let inferenceSessions = InferenceSessionsClient(
            current: { _ in nil },
            observeStream: { _, _ in AsyncStream { $0.finish() } },
            withSession: { capability, body in
                guard capability == .llm else { return }
                let (session, state) = try await leaseSource.nextSession()
                try await body(session, state)
            },
            runInferenceEvents: { command in
                AsyncStream { continuation in
                    continuation.yield(
                        .cancelled(
                            ConversationResponseCancelledEvent(
                                conversationID: command.request.conversationID,
                                responseID: command.request.responseID,
                                updatedAt: Date()
                            )
                        )
                    )
                    continuation.finish()
                }
            },
            resumeInferenceEvents: { command in
                AsyncStream { continuation in
                    continuation.yield(
                        .cancelled(
                            ConversationResponseCancelledEvent(
                                conversationID: command.request.conversationID,
                                responseID: command.request.responseID,
                                updatedAt: Date()
                            )
                        )
                    )
                    continuation.finish()
                }
            },
            cancelInference: { _ in }
        )

        let facet = LocalMessageFacet(
            conversationRepo: conversationRepo,
            messageRepo: messageRepo,
            inferenceRunner: runner,
            eventEmitter: eventEmitter,
            runtimeStore: runtimeStore,
            dateProvider: DateProvider(now: { localFacetFixedDate }),
            inferenceSessions: inferenceSessions,
            locationAuthorization: .testValue
        )

        let conversationID = UUID()
        try await conversationRepo.create(
            id: conversationID,
            createdAt: localFacetFixedDate,
            state: .idle
        )

        let userMessage = MessageSnapshot(
            id: UUID(),
            conversationId: conversationID,
            seq: 0,
            isDeleted: false,
            role: .user,
            text: "Ping?",
            createdAt: localFacetFixedDate,
            updatedAt: localFacetFixedDate
        )
        try await messageRepo.upsert(userMessage)

        let assistantMessage = MessageSnapshot(
            id: UUID(),
            conversationId: conversationID,
            seq: 1,
            isDeleted: false,
            role: .assistant,
            text: "Ready.",
            createdAt: localFacetFixedDate.addingTimeInterval(1),
            updatedAt: localFacetFixedDate.addingTimeInterval(1)
        )
        try await messageRepo.upsert(assistantMessage)

        let request = LocalMessageRequest(
            session: nil,
            conversationID: conversationID,
            items: [],
            model: "gemma",
            params: nil,
            source: .ui,
            replyTo: userMessage.id,
            requestID: UUID(),
            responseID: UUID()
        )

        do {
            try await facet.startResponse(request)
            XCTFail("Expected session unavailable before reconnect")
        } catch {
            XCTAssertEqual((error as? AppError)?.code, .provider(.sessionUnavailable))
        }

        try await facet.startResponse(request)

        let recorded = await runner.recordedRequests()
        XCTAssertEqual(recorded.count, 1)
        XCTAssertEqual(recorded.first?.session.provider?.id, reconnectState.provider?.id)
    }
}

private extension ClientToolCatalogClient {
    static func testSnapshot(_ tools: [ToolDefinitionDTO]) -> Self {
        Self(
            snapshot: { _ in tools },
            observeChanges: {
                AsyncStream { continuation in
                    continuation.finish()
                }
            }
        )
    }
}

private func makeCustomToolDefinition(
    id: String,
    name: String,
    enabled: Bool
) -> ToolDefinitionDTO {
    ToolDefinitionDTO(
        id: id,
        name: name,
        display_name: name.capitalized,
        description: "\(name) description",
        input_schema: .object([
            "type": .string("object"),
            "properties": .object([:]),
            "additionalProperties": .bool(false)
        ]),
        enabled: enabled
    )
}
