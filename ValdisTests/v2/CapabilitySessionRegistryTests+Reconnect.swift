import XCTest
@testable import Valdis

extension CapabilitySessionRegistryTests {
    func testTransportReconnectTriggersHandshake() async throws {
        let capability = CountingLlmCapability()
        let llmFactory = LlmCapabilityFactory { _ in
            (capability, nil)
        }
        let sessionRegistry = CapabilitySessionStateRegistry()
        let providerStore = ProviderSnapshotStore()
        let registry = CapabilitySessionRegistry(
            sessionRegistry: sessionRegistry,
            llmFactory: llmFactory,
            sttFactory: .unsupported,
            ttsFactory: .unsupported,
            policy: SessionPolicy(),
            providerInstances: .test(store: providerStore),
            storageSelections: .noop,
        )
        let transport = InertTransportConnection()

        let snapshot = makeSnapshot(
            capability: .llm,
            kind: .serverBacked,
            baseURL: "https://example.com"
        )

        try await applySelection(snapshot, capability: .llm, registry: registry, store: providerStore)
        let connected = await awaitState(sessionRegistry, capability: .llm) { $0.phase == .connected }
        XCTAssertTrue(connected)
        let initialCount = await capability.count()
        XCTAssertEqual(initialCount, 1)

        await registry.handleTransportEvent(
            capability: .llm,
            transport: transport,
            event: .disconnected(RealtimeSessionDisconnection(reason: nil, willRetry: true))
        )

        await registry.handleTransportEvent(
            capability: .llm,
            transport: transport,
            event: .connected
        )

        let reconnectCount = await capability.count()
        XCTAssertEqual(reconnectCount, 2)
    }

    func testStaleHandshakeFailureDoesNotTearDownNewSession() async throws {
        enum HandshakeError: Error {
            case failed
        }

        let gate = LlmHandshakeGate()
        let sessionRegistry = CapabilitySessionStateRegistry()
        let providerStore = ProviderSnapshotStore()

        let firstSnapshot = makeSnapshot(
            capability: .llm,
            kind: .ollama,
            baseURL: "http://provider-a.local"
        )
        let secondSnapshot = makeSnapshot(
            capability: .llm,
            kind: .ollama,
            baseURL: "http://provider-b.local"
        )

        let registry = CapabilitySessionRegistry(
            sessionRegistry: sessionRegistry,
            llmFactory: LlmCapabilityFactory { snapshot in
                if snapshot.id == firstSnapshot.id {
                    return (
                        GatedFailingLlmCapability(
                            snapshot: snapshot,
                            gate: gate
                        ),
                        nil
                    )
                } else {
                    return (CapabilityRegistryTestLlmCapability(), nil)
                }
            },
            sttFactory: .unsupported,
            ttsFactory: .unsupported,
            policy: SessionPolicy(),
            providerInstances: .test(store: providerStore),
            storageSelections: .noop,
        )

        try await applySelection(firstSnapshot, capability: .llm, registry: registry, store: providerStore)
        await gate.awaitRegistration(of: firstSnapshot.id)

        try await applySelection(secondSnapshot, capability: .llm, registry: registry, store: providerStore)
        let connectedSecond = await awaitState(sessionRegistry, capability: .llm) { state in
            state.provider?.id == secondSnapshot.id && state.phase == .connected
        }
        XCTAssertTrue(connectedSecond)

        await gate.fail(id: firstSnapshot.id, error: HandshakeError.failed)
        try await Task.sleep(nanoseconds: 200_000_000)

        let current = await sessionRegistry.currentState(for: .llm)
        XCTAssertEqual(current.provider?.id, secondSnapshot.id)
        XCTAssertEqual(current.phase, .connected)
    }

    func testServerBackedStartFailureRetriesConnection() async throws {
        actor AttemptTracker {
            private var attempts = 0
            func next() -> Int {
                attempts += 1
                return attempts
            }

            func count() -> Int { attempts }
        }

        enum FactoryError: Error {
            case bootFailed
        }

        let tracker = AttemptTracker()
        let llmFactory = LlmCapabilityFactory { snapshot in
            let attempt = await tracker.next()
            if attempt == 1 {
                throw FactoryError.bootFailed
            }
            return (CapabilityRegistryTestLlmCapability(), nil)
        }
        let sessionRegistry = CapabilitySessionStateRegistry()
        let providerStore = ProviderSnapshotStore()
        let policy = SessionPolicy(
            reconnectDelay: .zero,
            retryPolicy: .init(delay: .zero)
        )
        let registry = CapabilitySessionRegistry(
            sessionRegistry: sessionRegistry,
            llmFactory: llmFactory,
            sttFactory: .unsupported,
            ttsFactory: .unsupported,
            policy: policy,
            providerInstances: .test(store: providerStore),
            storageSelections: .noop,
        )

        let snapshot = makeSnapshot(
            capability: .llm,
            kind: .serverBacked,
            baseURL: "https://example.com"
        )

        try await applySelection(snapshot, capability: .llm, registry: registry, store: providerStore)
        let connected = await awaitState(sessionRegistry, capability: .llm) { $0.phase == .connected }
        XCTAssertTrue(connected, "Expected server-backed provider to reconnect after initial failure")
        let attempts = await tracker.count()
        XCTAssertEqual(attempts, 2)
    }

    func testLlmPeriodicProbeFailureEmitsSyntheticDisconnection() async {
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
            baseURL: "wss://example.com"
        )
        await registry.updateState(for: .llm) { state in
            state.provider = snapshot
            state.phase = .connected
            state.failure = nil
        }

        let session = LlmSession(
            snapshot: snapshot,
            capability: CapabilityRegistryTestLlmCapability(),
            policy: SessionPolicy()
        )

        await registry._testInjectLlmConnection(
            snapshot: snapshot,
            session: session
        )

        await registry.handleLlmPeriodicProbeFailure(
            session: session,
            snapshot: snapshot,
            error: AppError(
                code: .provider(.operationFailed),
                details: AppErrorDetails([
                    "provider_reason": "probe failed"
                ])
            )
        )

        let current = await sessionRegistry.currentState(for: .llm)
        XCTAssertEqual(current.phase, .connecting)
        XCTAssertEqual(
            current.failure?.displayMessage,
            AppError(code: .provider(.operationFailed)).userFacingMessage
        )

        let hasConnection = await registry._testHasActiveConnection(.llm)
        XCTAssertTrue(hasConnection)
    }
}
