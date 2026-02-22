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
            event: .connected
        )

        var current = await sessionRegistry.currentState(for: .llm)
        XCTAssertEqual(current.phase, .connecting)
        XCTAssertNil(current.failure)

        await registry.handleTransportEvent(
            capability: .llm,
            event: .disconnected(RealtimeSessionDisconnection(reason: "network jitter", willRetry: true))
        )

        current = await sessionRegistry.currentState(for: .llm)
        XCTAssertEqual(current.phase, .connecting)
        XCTAssertEqual(current.failure?.displayMessage, "network jitter")

        await registry.handleTransportEvent(
            capability: .llm,
            event: .disconnected(RealtimeSessionDisconnection(reason: "fatal drop", willRetry: false))
        )

        current = await sessionRegistry.currentState(for: .llm)
        XCTAssertEqual(current.phase, .failed)
        XCTAssertEqual(current.failure?.displayMessage, "fatal drop")

        await registry.handleTransportEvent(
            capability: .llm,
            event: .failure(RealtimeSessionFailure(error: RealtimeErrorPayload(message: "codec failure")))
        )

        current = await sessionRegistry.currentState(for: .llm)
        XCTAssertEqual(current.phase, .failed)
        XCTAssertEqual(current.failure?.displayMessage, "codec failure")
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
                await registry.handleLlmHandshakeFailure(
                    session: session,
                    snapshot: snapshot,
                    error: TransportError.localFailure("WebSocket connection is not established")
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
    }

}
