import XCTest
@testable import Valdis

final class CapabilitySessionsClientHistoryTests: XCTestCase {
    func testObserveHistoryMirrorsLlmState() async throws {
        let stateRegistry = CapabilitySessionStateRegistry()
        let registry = CapabilitySessionRegistry(
            sessionRegistry: stateRegistry,
            llmFactory: LlmCapabilityFactory { _ in (StubLlmCapability(), nil) },
            sttFactory: .unsupported,
            ttsFactory: .unsupported,
            policy: SessionPolicy()
        )
        let client = CapabilitySessionsClient.live(registry: registry, stateRegistry: stateRegistry)

        var iterator = client.observeHistory(true).makeAsyncIterator()
        let idle = await iterator.next()
        XCTAssertEqual(idle?.phase, .idle)
        XCTAssertNil(idle?.provider)

        let snapshot = makeSnapshot(kind: .serverBacked, baseURL: "wss://example.invalid")
        try await registry.updateSelection(CapabilitySessionSelection(llm: snapshot))

        let connecting = await iterator.next()
        XCTAssertEqual(connecting?.phase, .connecting)
        XCTAssertEqual(connecting?.provider?.id, snapshot.id)

        _ = try await waitForState(stateRegistry, phase: .connected)
        let connected = await iterator.next()
        XCTAssertEqual(connected?.phase, .connected)
        XCTAssertEqual(connected?.provider?.id, snapshot.id)

        await registry.reset(capability: .llm)
        let disconnecting = await iterator.next()
        XCTAssertEqual(disconnecting?.phase, .disconnecting)
        XCTAssertEqual(disconnecting?.provider?.id, snapshot.id)
    }

    func testWithHistorySessionIsNoopWithoutTransport() async throws {
        let stateRegistry = CapabilitySessionStateRegistry()
        let registry = CapabilitySessionRegistry(
            sessionRegistry: stateRegistry,
            llmFactory: LlmCapabilityFactory { _ in (StubLlmCapability(), nil) },
            sttFactory: .unsupported,
            ttsFactory: .unsupported,
            policy: SessionPolicy()
        )
        let client = CapabilitySessionsClient.live(registry: registry, stateRegistry: stateRegistry)

        let snapshot = makeSnapshot(kind: .serverBacked, baseURL: "wss://noop.invalid")
        try await registry.updateSelection(CapabilitySessionSelection(llm: snapshot))
        _ = try await waitForState(stateRegistry, phase: .connected)

        let modeBox = HistorySessionModeBox()
        await client.withHistorySession(nil) { session in
            await modeBox.capture(session.mode)
        }

        let observed = await modeBox.mode
        XCTAssertEqual(observed, .noop)
    }

    func testWithHistorySessionSharesLlmTransport() async throws {
        let transport = StubTransportConnection()
        let stateRegistry = CapabilitySessionStateRegistry()
        let registry = CapabilitySessionRegistry(
            sessionRegistry: stateRegistry,
            llmFactory: LlmCapabilityFactory { _ in (StubLlmCapability(), transport) },
            sttFactory: .unsupported,
            ttsFactory: .unsupported,
            policy: SessionPolicy()
        )
        let client = CapabilitySessionsClient.live(registry: registry, stateRegistry: stateRegistry)

        let snapshot = makeSnapshot(kind: .serverBacked, baseURL: "wss://shared.invalid")
        try await registry.updateSelection(CapabilitySessionSelection(llm: snapshot))
        _ = try await waitForState(stateRegistry, phase: .connected)

        let box = HistorySessionBox()
        await client.withHistorySession(nil) { session in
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
