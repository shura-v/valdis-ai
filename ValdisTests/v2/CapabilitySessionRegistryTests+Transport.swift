import XCTest
@testable import Valdis

extension CapabilitySessionRegistryTests {
    func testTransportEventsUpdateSessionState() async {
        let sessionRegistry = CapabilitySessionStateRegistry()
        let registry = CapabilitySessionRegistry(
            sessionRegistry: sessionRegistry,
            llmFactory: .unsupported,
            sttFactory: .unsupported,
            ttsFactory: .unsupported,
            policy: SessionPolicy()
        )
        let transport = InertTransportConnection()

        await registry.updateState(for: .llm) { state in
            state.provider = makeSnapshot(
                capability: .llm,
                kind: .ollama,
                baseURL: "http://example.local"
            )
            state.phase = .connecting
            state.failure = nil
        }

        await registry.handleTransportEvent(
            capability: .llm,
            transport: transport,
            event: .connected
        )

        var current = await sessionRegistry.currentState(for: .llm)
        XCTAssertEqual(current.phase, .connecting)
        XCTAssertNil(current.failure)

        await registry.handleTransportEvent(
            capability: .llm,
            transport: transport,
            event: .disconnected(RealtimeSessionDisconnection(reason: "network jitter", willRetry: true))
        )

        current = await sessionRegistry.currentState(for: .llm)
        XCTAssertEqual(current.phase, .connecting)
        XCTAssertEqual(current.failure?.displayMessage, "network jitter")

        await registry.handleTransportEvent(
            capability: .llm,
            transport: transport,
            event: .disconnected(RealtimeSessionDisconnection(reason: "fatal drop", willRetry: false))
        )

        current = await sessionRegistry.currentState(for: .llm)
        XCTAssertEqual(current.phase, .failed)
        XCTAssertEqual(current.failure?.displayMessage, "fatal drop")

        await registry.handleTransportEvent(
            capability: .llm,
            transport: transport,
            event: .failure(RealtimeSessionFailure(error: RealtimeErrorPayload(message: "codec failure")))
        )

        current = await sessionRegistry.currentState(for: .llm)
        XCTAssertEqual(current.phase, .failed)
        XCTAssertEqual(
            current.failure?.displayMessage,
            AppError.fromUntypedRealtimePayload(
                RealtimeErrorPayload(message: "codec failure")
            ).userFacingMessage
        )

        let appError = AppError(
            code: .realtime(.unsupportedEvent),
            context: .realtimeWebSocket,
            details: AppErrorDetails(["event_type": "some.future.event"]),
            underlying: nil
        )
        await registry.handleTransportEvent(
            capability: .llm,
            transport: transport,
            event: .failure(
                RealtimeSessionFailure(
                    error: RealtimeErrorPayload(
                        message: appError.userFacingMessage,
                        details: [
                            "app_error_code": appError.code.stableCode,
                            "event_type": "some.future.event"
                        ]
                    ),
                    appError: appError
                )
            )
        )

        current = await sessionRegistry.currentState(for: .llm)
        XCTAssertEqual(current.phase, .failed)
        XCTAssertEqual(current.failure?.appError?.code, .realtime(.unsupportedEvent))
        XCTAssertEqual(
            current.failure?.displayMessage,
            appError.userFacingMessage
        )
    }

    func testRedundantConnectedEventKeepsStateConnected() async {
        let sessionRegistry = CapabilitySessionStateRegistry()
        let registry = CapabilitySessionRegistry(
            sessionRegistry: sessionRegistry,
            llmFactory: .unsupported,
            sttFactory: .unsupported,
            ttsFactory: .unsupported,
            policy: SessionPolicy()
        )
        let transport = InertTransportConnection()

        await registry.updateState(for: .llm) { state in
            state.provider = makeSnapshot(
                capability: .llm,
                kind: .serverBacked,
                baseURL: "wss://example.com"
            )
            state.phase = .connected
            state.failure = SessionFailure(
                reason: .networkLost,
                message: "previous drop",
                occurredAt: .now
            )
        }

        await registry.handleTransportEvent(
            capability: .llm,
            transport: transport,
            event: .connected
        )

        let current = await sessionRegistry.currentState(for: .llm)
        XCTAssertEqual(current.phase, .connected)
        XCTAssertNil(current.failure)
    }

    func testTransportMessageDoesNotEmitSessionStateWhileConnectedClearsFailure() async {
        let sessionRegistry = CapabilitySessionStateRegistry()
        let registry = CapabilitySessionRegistry(
            sessionRegistry: sessionRegistry,
            llmFactory: .unsupported,
            sttFactory: .unsupported,
            ttsFactory: .unsupported,
            policy: SessionPolicy()
        )
        let transport = InertTransportConnection()

        let snapshot = makeSnapshot(
            capability: .llm,
            kind: .serverBacked,
            baseURL: "https://example.com"
        )

        await registry.updateState(for: .llm) { state in
            state.provider = snapshot
            state.phase = .failed
            state.failure = SessionFailure(
                reason: .networkLost,
                message: "previous failure",
                occurredAt: .now
            )
        }

        let stream = await sessionRegistry.observe(capability: .llm, replayCurrent: false)
        let probe = SessionStateStreamProbe()
        let streamTask = Task {
            var iterator = stream.makeAsyncIterator()
            while let state = await iterator.next() {
                await probe.append(state)
            }
        }
        defer { streamTask.cancel() }

        let envelope = RealtimeEventEnvelope(type: .historySyncResponse, payloadData: Data())
        await registry.handleTransportEvent(
            capability: .llm,
            transport: transport,
            event: .message(envelope)
        )

        await Task.yield()
        let messageEmissions = await probe.count()
        XCTAssertEqual(messageEmissions, 0)

        let stateAfterMessage = await sessionRegistry.currentState(for: .llm)
        XCTAssertEqual(stateAfterMessage.phase, .failed)
        XCTAssertEqual(stateAfterMessage.failure?.displayMessage, "previous failure")

        await registry.handleTransportEvent(
            capability: .llm,
            transport: transport,
            event: .connected
        )

        let connectedState = await waitForValue(
            timeout: 1,
            pollInterval: 10_000_000
        ) {
            await probe.last()
        }

        XCTAssertNotNil(connectedState, "Expected connected event to emit a new session state")
        XCTAssertEqual(connectedState?.phase, .connecting)
        XCTAssertNil(connectedState?.failure)
    }

    func testTransportToolExecuteRequestDispatchesToRegisteredHandler() async throws {
        let sessionRegistry = CapabilitySessionStateRegistry()
        let recorder = InvocationRecorder<ToolExecuteRequestEvent>()
        let registry = CapabilitySessionRegistry(
            sessionRegistry: sessionRegistry,
            llmFactory: .unsupported,
            sttFactory: .unsupported,
            ttsFactory: .unsupported,
            policy: SessionPolicy(),
            toolExecuteRequestHandler: { request, _ in
                await recorder.record(request)
            }
        )
        let transport = InertTransportConnection()

        let event = ToolExecuteRequestEvent(
            request_id: UUID(),
            conversation_id: UUID(),
            response_id: UUID(),
            tool_call_id: UUID(),
            tool_name: CurrentDateTimeTool.name,
            arguments: .object([:])
        )

        await registry.handleTransportEvent(
            capability: .llm,
            transport: transport,
            event: .message(try RealtimeEventEnvelope(event))
        )

        await assertRecorderCount(recorder, equals: 1)
        let requests = await recorder.values()
        XCTAssertEqual(requests.first, event)
    }

    func testTransportConversationToolsSkipDispatchesToRegisteredHandler() async throws {
        let sessionRegistry = CapabilitySessionStateRegistry()
        let recorder = InvocationRecorder<ConversationToolsSkipEvent>()
        let registry = CapabilitySessionRegistry(
            sessionRegistry: sessionRegistry,
            llmFactory: .unsupported,
            sttFactory: .unsupported,
            ttsFactory: .unsupported,
            policy: SessionPolicy(),
            conversationToolsSkipHandler: { event in
                await recorder.record(event)
            }
        )
        let transport = InertTransportConnection()

        let event = ConversationToolsSkipEvent(
            conversation_id: UUID(),
            response_id: UUID()
        )

        await registry.handleTransportEvent(
            capability: .llm,
            transport: transport,
            event: .message(try RealtimeEventEnvelope(event))
        )

        await assertRecorderCount(recorder, equals: 1)
        let events = await recorder.values()
        XCTAssertEqual(events.first, event)
    }

    func testTransportToolExecuteAbortCancelsTrackedToolExecutionTask() async throws {
        let sessionRegistry = CapabilitySessionStateRegistry()
        let phaseRecorder = InvocationRecorder<String>()
        let registry = CapabilitySessionRegistry(
            sessionRegistry: sessionRegistry,
            llmFactory: .unsupported,
            sttFactory: .unsupported,
            ttsFactory: .unsupported,
            policy: SessionPolicy(),
            toolExecuteRequestHandler: { _, _ in
                await phaseRecorder.record("started")
                do {
                    try await Task.sleep(nanoseconds: 5_000_000_000)
                    await phaseRecorder.record("completed")
                } catch {
                    await phaseRecorder.record("cancelled")
                }
            }
        )
        let transport = InertTransportConnection()

        let request = ToolExecuteRequestEvent(
            request_id: UUID(),
            conversation_id: UUID(),
            response_id: UUID(),
            tool_call_id: UUID(),
            tool_name: CurrentDateTimeTool.name,
            arguments: .object([:])
        )

        await registry.handleTransportEvent(
            capability: .llm,
            transport: transport,
            event: .message(try RealtimeEventEnvelope(request))
        )

        await assertRecorderCount(phaseRecorder, equals: 1)

        await registry.handleTransportEvent(
            capability: .llm,
            transport: transport,
            event: .message(
                try RealtimeEventEnvelope(
                    ToolExecuteAbortEvent(
                        request_id: request.request_id,
                        conversation_id: request.conversation_id,
                        response_id: request.response_id,
                        tool_call_id: request.tool_call_id,
                        tool_name: request.tool_name
                    )
                )
            )
        )

        let cancelled = await waitUntil(timeout: 1) {
            let values = await phaseRecorder.values()
            return values.contains("cancelled")
        }
        XCTAssertTrue(cancelled)
        let values = await phaseRecorder.values()
        XCTAssertFalse(values.contains("completed"))
    }

    func testTransportToolExecuteAbortBeforeRequestPreventsLateExecutionStart() async throws {
        let sessionRegistry = CapabilitySessionStateRegistry()
        let recorder = InvocationRecorder<String>()
        let registry = CapabilitySessionRegistry(
            sessionRegistry: sessionRegistry,
            llmFactory: .unsupported,
            sttFactory: .unsupported,
            ttsFactory: .unsupported,
            policy: SessionPolicy(),
            toolExecuteRequestHandler: { _, _ in
                await recorder.record("started")
            }
        )
        let transport = InertTransportConnection()

        let request = ToolExecuteRequestEvent(
            request_id: UUID(),
            conversation_id: UUID(),
            response_id: UUID(),
            tool_call_id: UUID(),
            tool_name: CurrentDateTimeTool.name,
            arguments: .object([:])
        )

        await registry.handleTransportEvent(
            capability: .llm,
            transport: transport,
            event: .message(
                try RealtimeEventEnvelope(
                    ToolExecuteAbortEvent(
                        request_id: request.request_id,
                        conversation_id: request.conversation_id,
                        response_id: request.response_id,
                        tool_call_id: request.tool_call_id,
                        tool_name: request.tool_name
                    )
                )
            )
        )

        await registry.handleTransportEvent(
            capability: .llm,
            transport: transport,
            event: .message(try RealtimeEventEnvelope(request))
        )

        try await Task.sleep(for: .milliseconds(50))
        let values = await recorder.values()
        XCTAssertTrue(values.isEmpty)
    }

    func testTransportToolExecuteRequestDoesNotBlockDisconnectHandling() async throws {
        let sessionRegistry = CapabilitySessionStateRegistry()
        let startRecorder = InvocationRecorder<ToolExecuteRequestEvent>()
        let registry = CapabilitySessionRegistry(
            sessionRegistry: sessionRegistry,
            llmFactory: .unsupported,
            sttFactory: .unsupported,
            ttsFactory: .unsupported,
            policy: SessionPolicy(),
            toolExecuteRequestHandler: { request, _ in
                await startRecorder.record(request)
                try? await Task.sleep(nanoseconds: 200_000_000)
            }
        )
        let transport = InertTransportConnection()

        await registry.updateState(for: .llm) { state in
            state.provider = makeSnapshot(
                capability: .llm,
                kind: .serverBacked,
                baseURL: "wss://example.com"
            )
            state.phase = .connected
            state.failure = nil
        }

        let request = ToolExecuteRequestEvent(
            request_id: UUID(),
            conversation_id: UUID(),
            response_id: UUID(),
            tool_call_id: UUID(),
            tool_name: CurrentDateTimeTool.name,
            arguments: .object([:])
        )

        await registry.handleTransportEvent(
            capability: .llm,
            transport: transport,
            event: .message(try RealtimeEventEnvelope(request))
        )

        await assertRecorderCount(startRecorder, equals: 1)

        await registry.handleTransportEvent(
            capability: .llm,
            transport: transport,
            event: .disconnected(
                RealtimeSessionDisconnection(reason: "network drop", willRetry: false)
            )
        )

        let current = await sessionRegistry.currentState(for: .llm)
        XCTAssertEqual(current.phase, .failed)
        XCTAssertEqual(current.failure?.displayMessage, "network drop")
    }

    func testTransportDisconnectCancelsInFlightToolExecutionTask() async throws {
        let sessionRegistry = CapabilitySessionStateRegistry()
        let phaseRecorder = InvocationRecorder<String>()
        let registry = CapabilitySessionRegistry(
            sessionRegistry: sessionRegistry,
            llmFactory: .unsupported,
            sttFactory: .unsupported,
            ttsFactory: .unsupported,
            policy: SessionPolicy(),
            toolExecuteRequestHandler: { _, _ in
                await phaseRecorder.record("started")
                do {
                    try await Task.sleep(nanoseconds: 5_000_000_000)
                    await phaseRecorder.record("completed")
                } catch {
                    await phaseRecorder.record("cancelled")
                }
            }
        )
        let transport = InertTransportConnection()

        await registry.updateState(for: .llm) { state in
            state.provider = makeSnapshot(
                capability: .llm,
                kind: .serverBacked,
                baseURL: "wss://example.com"
            )
            state.phase = .connected
            state.failure = nil
        }

        let request = ToolExecuteRequestEvent(
            request_id: UUID(),
            conversation_id: UUID(),
            response_id: UUID(),
            tool_call_id: UUID(),
            tool_name: CurrentDateTimeTool.name,
            arguments: .object([:])
        )

        await registry.handleTransportEvent(
            capability: .llm,
            transport: transport,
            event: .message(try RealtimeEventEnvelope(request))
        )

        await assertRecorderCount(phaseRecorder, equals: 1)

        await registry.handleTransportEvent(
            capability: .llm,
            transport: transport,
            event: .disconnected(
                RealtimeSessionDisconnection(reason: "network drop", willRetry: false)
            )
        )

        let cancelled = await waitUntil(timeout: 1) {
            let values = await phaseRecorder.values()
            return values.contains("cancelled")
        }
        XCTAssertTrue(cancelled)
        let values = await phaseRecorder.values()
        XCTAssertFalse(values.contains("completed"))
    }

    func testTransportIgnoresDuplicateToolExecuteRequestID() async throws {
        let sessionRegistry = CapabilitySessionStateRegistry()
        let recorder = InvocationRecorder<String>()
        let requestID = UUID()
        let registry = CapabilitySessionRegistry(
            sessionRegistry: sessionRegistry,
            llmFactory: .unsupported,
            sttFactory: .unsupported,
            ttsFactory: .unsupported,
            policy: SessionPolicy(),
            toolExecuteRequestHandler: { _, _ in
                await recorder.record("started")
                try? await Task.sleep(nanoseconds: 200_000_000)
            }
        )
        let transport = InertTransportConnection()

        let request = ToolExecuteRequestEvent(
            request_id: requestID,
            conversation_id: UUID(),
            response_id: UUID(),
            tool_call_id: UUID(),
            tool_name: CurrentDateTimeTool.name,
            arguments: .object([:])
        )

        await registry.handleTransportEvent(
            capability: .llm,
            transport: transport,
            event: .message(try RealtimeEventEnvelope(request))
        )
        await registry.handleTransportEvent(
            capability: .llm,
            transport: transport,
            event: .message(try RealtimeEventEnvelope(request))
        )

        try await Task.sleep(for: .milliseconds(50))
        let values = await recorder.values()
        XCTAssertEqual(values, ["started"])
    }

    func testLlmHandshakePopulatesInventory() async throws {
        let models = [
            LlmModel(id: "llama3", supportedInputs: .init(text: .supported, image: .supported)),
            LlmModel(id: "phi3", supportedInputs: .init(text: .supported, image: .unknown))
        ]
        let capability = InventoryReportingLlmCapability(models: models)
        let sessionRegistry = CapabilitySessionStateRegistry()
        let providerStore = ProviderSnapshotStore()
        let registry = CapabilitySessionRegistry(
            sessionRegistry: sessionRegistry,
            llmFactory: LlmCapabilityFactory { _ in (capability, nil) },
            sttFactory: .unsupported,
            ttsFactory: .unsupported,
            policy: SessionPolicy(),
            providerInstances: .test(store: providerStore),
            storageSelections: .noop,
        )

        let snapshot = makeSnapshot(
            capability: .llm,
            kind: .serverBacked,
            baseURL: "https://example.com"
        )

        try await applySelection(snapshot, capability: .llm, registry: registry, store: providerStore)

        let expectedInventory = [
            CapabilityInventoryItem.llmModel(
                id: "llama3",
                metadata: .init(supportedInputs: .init(text: .supported, image: .supported))
            ),
            CapabilityInventoryItem.llmModel(
                id: "phi3",
                metadata: .init(supportedInputs: .init(text: .supported, image: .unknown))
            )
        ]
        let populated = await awaitState(sessionRegistry, capability: .llm) { state in
            state.phase == .connected && state.inventory == expectedInventory
        }
        XCTAssertTrue(populated, "Expected handshake to populate inventory before connected phase completes")

        let current = await sessionRegistry.currentState(for: .llm)
        XCTAssertEqual(current.inventory, expectedInventory)
    }

    func testServerBackedHandshakeFailureTearsDownConnection() async {
        let sessionRegistry = CapabilitySessionStateRegistry()
        let policy = SessionPolicy(reconnectDelay: .zero)
        let registry = CapabilitySessionRegistry(
            sessionRegistry: sessionRegistry,
            llmFactory: .unsupported,
            sttFactory: .unsupported,
            ttsFactory: .unsupported,
            policy: policy,
            providerInstances: .noop,
            storageSelections: .noop,
        )

        let snapshot = makeSnapshot(
            capability: .llm,
            kind: .serverBacked,
            baseURL: "wss://example.com"
        )
        await registry.updateState(for: .llm) { state in
            state.provider = snapshot
            state.phase = .connecting
            state.failure = nil
        }

        let session = LlmSession(
            snapshot: snapshot,
            capability: CapabilityRegistryTestLlmCapability(),
            policy: policy
        )

        await registry._testInjectLlmConnection(
            snapshot: snapshot,
            session: session
        )

        let didHandleFailure = await withTaskGroup(of: Bool.self) { group in
            group.addTask {
                var transportError = AppError.from(
                    NSError(
                        domain: "Valdis.Transport",
                        code: 0,
                        userInfo: [NSLocalizedDescriptionKey: "WebSocket connection is not established"]
                    ),
                    context: .realtimeWebSocket
                )
                transportError.code = .realtime(.socketNotConnected)
                transportError.details = AppErrorDetails([
                    "transport_error": "socket_not_connected",
                    "transport_reason": "WebSocket connection is not established"
                ])
                await registry.handleLlmHandshakeFailure(
                    session: session,
                    snapshot: snapshot,
                    error: transportError
                )
                return true
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(1))
                return false
            }
            let result = await group.next() ?? false
            group.cancelAll()
            return result
        }
        XCTAssertTrue(didHandleFailure, "Handshake failure handling timed out")

        let hasConnection = await registry._testHasActiveConnection(.llm)
        XCTAssertFalse(
            hasConnection,
            "Expected server-backed handshake failure to tear down the active connection"
        )

        let state = await sessionRegistry.currentState(for: .llm)
        XCTAssertEqual(state.phase, .disconnecting)
        XCTAssertEqual(state.failure?.reason, .networkLost)
        XCTAssertEqual(state.failure?.message, "WebSocket connection is not established")
        XCTAssertEqual(state.failure?.appError?.code, .realtime(.socketNotConnected))
    }

}
