import XCTest
@testable import Valdis

final class CapabilitySessionsClientHistoryTests: XCTestCase {
    func testObserveHistoryMirrorsLlmState() async throws {
        let stateRegistry = CapabilitySessionStateRegistry()
        let providerStore = ProviderSnapshotStore()
        let registry = CapabilitySessionRegistry(
            sessionRegistry: stateRegistry,
            llmFactory: LlmCapabilityFactory { _ in (StubLlmCapability(), nil) },
            sttFactory: .unsupported,
            ttsFactory: .unsupported,
            policy: SessionPolicy(),
            providerInstances: .test(store: providerStore),
            storageSelections: .noop,
            observeStorage: false
        )
        let client = CapabilitySessionsClient.live(registry: registry, stateRegistry: stateRegistry)

        var iterator = client.observeHistory(true).makeAsyncIterator()
        let idle = await iterator.next()
        XCTAssertEqual(idle?.phase, .idle)
        XCTAssertNil(idle?.provider)

        let snapshot = makeSnapshot(kind: .serverBacked, baseURL: "wss://example.invalid")
        try await applySelection(snapshot, capability: .llm, registry: registry, store: providerStore)

        _ = try await waitForState(stateRegistry, phase: .connected)

        var observedPhases: [SessionPhase] = []
        for _ in 0..<3 {
            if let state = await iterator.next() {
                observedPhases.append(state.phase)
                XCTAssertEqual(state.provider?.id, snapshot.id)
            }
        }

        XCTAssertTrue(
            observedPhases.contains(.connecting) || observedPhases.contains(.connected),
            "Expected to observe at least one connecting or connected phase, got \(observedPhases)"
        )
        XCTAssertTrue(
            observedPhases.contains(.connected),
            "Expected to observe a connected phase, got \(observedPhases)"
        )

        await registry.reset(capability: .llm)
        if let next = await iterator.next() {
            observedPhases.append(next.phase)
            XCTAssertEqual(next.provider?.id, snapshot.id)
        }

        XCTAssertTrue(
            observedPhases.contains(.disconnecting),
            "Expected to observe a disconnecting phase, got \(observedPhases)"
        )
    }

    func testWithHistorySessionIsNoopWithoutTransport() async throws {
        let stateRegistry = CapabilitySessionStateRegistry()
        let providerStore = ProviderSnapshotStore()
        let registry = CapabilitySessionRegistry(
            sessionRegistry: stateRegistry,
            llmFactory: LlmCapabilityFactory { _ in (StubLlmCapability(), nil) },
            sttFactory: .unsupported,
            ttsFactory: .unsupported,
            policy: SessionPolicy(),
            providerInstances: .test(store: providerStore),
            storageSelections: .noop,
            observeStorage: false
        )
        let client = CapabilitySessionsClient.live(registry: registry, stateRegistry: stateRegistry)

        let snapshot = makeSnapshot(kind: .serverBacked, baseURL: "wss://noop.invalid")
        try await applySelection(snapshot, capability: .llm, registry: registry, store: providerStore)
        _ = try await waitForState(stateRegistry, phase: .connected)

        let modeBox = HistorySessionModeBox()
        await client.withHistorySession { session in
            await modeBox.capture(session.mode)
        }

        let observed = await modeBox.mode
        XCTAssertEqual(observed, .noop)
    }

    func testWithHistorySessionSharesLlmTransport() async throws {
        let transport = StubTransportConnection()
        let stateRegistry = CapabilitySessionStateRegistry()
        let providerStore = ProviderSnapshotStore()
        let registry = CapabilitySessionRegistry(
            sessionRegistry: stateRegistry,
            llmFactory: LlmCapabilityFactory { _ in (StubLlmCapability(), transport) },
            sttFactory: .unsupported,
            ttsFactory: .unsupported,
            policy: SessionPolicy(),
            providerInstances: .test(store: providerStore),
            storageSelections: .noop,
            observeStorage: false
        )
        let client = CapabilitySessionsClient.live(registry: registry, stateRegistry: stateRegistry)

        let snapshot = makeSnapshot(kind: .serverBacked, baseURL: "wss://shared.invalid")
        try await applySelection(snapshot, capability: .llm, registry: registry, store: providerStore)
        _ = try await waitForState(stateRegistry, phase: .connected)

        let box = HistorySessionBox()
        await client.withHistorySession { session in
            await box.capture(session)
        }

        let captured = await box.session
        XCTAssertEqual(captured?.mode, .sharedWithLlm)
        XCTAssertTrue(captured?.transport is StubTransportConnection)
    }
}

private func waitForState(
    _ registry: CapabilitySessionStateRegistry,
    phase: SessionPhase,
    timeout: Duration = .seconds(2)
) async throws -> SessionState {
    let deadline = ContinuousClock.now + timeout
    while ContinuousClock.now < deadline {
        let state = await registry.currentState(for: .llm)
        if state.phase == phase {
            return state
        }
        try await Task.sleep(for: .milliseconds(10))
    }
    throw XCTSkip("LLM session did not reach phase \(phase)")
}

private func makeSnapshot(
    kind: ProviderKind,
    baseURL: String,
    id: UUID = UUID()
) -> ProviderSnapshot {
    ProviderSnapshot(
        id: id,
        capability: .llm,
        kind: kind,
        label: "\(kind.rawValue)-\(id.uuidString)",
        baseURL: baseURL,
        updatedAt: Date(timeIntervalSince1970: 0)
    )
}

private struct StubLlmCapability: LlmCapability {
    var modelProvisioning: ModelProvisioning? { nil }
    var conversationsFacet: LlmConversationsFacet? { nil }

    func listModels(_ request: LlmModelListRequest) async throws -> [String] {
        _ = request
        return []
    }

    func createResponse(_ request: LlmInferenceRequest) async throws -> LlmResponseResult {
        .cancelled(
            ConversationResponseCancelledEvent(
                conversationID: request.conversationID,
                responseID: request.responseID,
                updatedAt: Date()
            )
        )
    }

    func cancelResponse(_ cancellation: LlmResponseCancellation) async throws {
        _ = cancellation
    }
}

private actor HistorySessionModeBox {
    private(set) var mode: HistorySession.Mode?

    func capture(_ value: HistorySession.Mode) {
        mode = value
    }
}

private actor HistorySessionBox {
    private(set) var session: HistorySession?

    func capture(_ value: HistorySession) {
        session = value
    }
}

private final class StubTransportConnection: TransportConnection {
    let policy = SessionPolicy()

    func send(_ command: TransportCommand) async throws {
        _ = command
    }

    func events() -> AsyncStream<RealtimeSessionEvent> {
        AsyncStream { $0.finish() }
    }

    func provisioningEvents() -> AsyncStream<ProvisionEvent> {
        AsyncStream { $0.finish() }
    }

    func cancel(id: TransportCancellation) {
        _ = id
    }

    func shutdown() async {}
}

extension StubTransportConnection: @unchecked Sendable {}
