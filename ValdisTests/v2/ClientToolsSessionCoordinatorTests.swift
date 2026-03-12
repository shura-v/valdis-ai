import XCTest
@testable import Valdis

final class ClientToolsSessionCoordinatorTests: XCTestCase {
    func testConnectedServerBackedSessionSendsClientToolsSnapshot() async throws {
        let transport = RecordingTransportConnection()
        let defaultsStore = DefaultsHarness(
            useTools: true,
            enabledLocalTools: ["location"],
            useServerTools: true
        )
        let sessions = CapabilitySessionsHarness(
            transport: transport,
            initialState: SessionState(
                capability: .llm,
                provider: ProviderSnapshot(
                    id: UUID(),
                    capability: .llm,
                    kind: .serverBacked,
                    label: "Server",
                    baseURL: "wss://example.invalid"
                ),
                phase: .connected,
                failure: nil
            )
        )
        let coordinator = ClientToolsSessionCoordinator(
            capabilitySessions: sessions.client,
            defaults: defaultsStore.client
        )

        await coordinator.start()

        let envelope = try await waitForEnvelope(on: transport, matching: .clientToolsUpdated)
        let event = try XCTUnwrap(envelope.decode(ClientToolsUpdatedEvent.self))
        XCTAssertTrue(event.tools_enabled)
        XCTAssertTrue(event.use_server_tools)
        XCTAssertEqual(
            event.tools,
            expectedKnownTools(locationEnabled: true, currentDateTimeEnabled: false)
        )

        await coordinator.stop()
    }

    func testSettingsChangeResendsFullSnapshot() async throws {
        let transport = RecordingTransportConnection()
        let defaultsStore = DefaultsHarness(
            useTools: true,
            enabledLocalTools: [],
            useServerTools: false
        )
        let sessions = CapabilitySessionsHarness(
            transport: transport,
            initialState: SessionState(
                capability: .llm,
                provider: ProviderSnapshot(
                    id: UUID(),
                    capability: .llm,
                    kind: .serverBacked,
                    label: "Server",
                    baseURL: "wss://example.invalid"
                ),
                phase: .connected,
                failure: nil
            )
        )
        let coordinator = ClientToolsSessionCoordinator(
            capabilitySessions: sessions.client,
            defaults: defaultsStore.client
        )

        await coordinator.start()
        _ = try await waitForEnvelope(on: transport, matching: .clientToolsUpdated)
        let initialCount = await transport.commands().count

        defaultsStore.setEnabledLocalTools(["location"])

        try await waitForCondition(timeout: 2) {
            await transport.commands().count > initialCount
        }

        let recordedCommands = await transport.commands()
        let lastEnvelope = try XCTUnwrap(recordedCommands.last?.realtimeEnvelope)
        let event = try XCTUnwrap(lastEnvelope.decode(ClientToolsUpdatedEvent.self))
        XCTAssertTrue(event.tools_enabled)
        XCTAssertEqual(
            event.tools,
            expectedKnownTools(locationEnabled: true, currentDateTimeEnabled: false)
        )
        XCTAssertFalse(event.use_server_tools)

        await coordinator.stop()
    }

    func testDisabledLocalToolStillAppearsInSnapshot() async throws {
        let transport = RecordingTransportConnection()
        let defaultsStore = DefaultsHarness(
            useTools: true,
            enabledLocalTools: [],
            useServerTools: false
        )
        let sessions = CapabilitySessionsHarness(
            transport: transport,
            initialState: SessionState(
                capability: .llm,
                provider: ProviderSnapshot(
                    id: UUID(),
                    capability: .llm,
                    kind: .serverBacked,
                    label: "Server",
                    baseURL: "wss://example.invalid"
                ),
                phase: .connected,
                failure: nil
            )
        )
        let coordinator = ClientToolsSessionCoordinator(
            capabilitySessions: sessions.client,
            defaults: defaultsStore.client
        )

        await coordinator.start()

        let envelope = try await waitForEnvelope(on: transport, matching: .clientToolsUpdated)
        let event = try XCTUnwrap(envelope.decode(ClientToolsUpdatedEvent.self))
        XCTAssertTrue(event.tools_enabled)
        XCTAssertEqual(
            event.tools,
            expectedKnownTools(locationEnabled: false, currentDateTimeEnabled: false)
        )

        await coordinator.stop()
    }

    func testToolsDisabledSendsEmptySnapshot() async throws {
        let transport = RecordingTransportConnection()
        let defaultsStore = DefaultsHarness(
            useTools: false,
            enabledLocalTools: ["location"],
            useServerTools: true
        )
        let sessions = CapabilitySessionsHarness(
            transport: transport,
            initialState: SessionState(
                capability: .llm,
                provider: ProviderSnapshot(
                    id: UUID(),
                    capability: .llm,
                    kind: .serverBacked,
                    label: "Server",
                    baseURL: "wss://example.invalid"
                ),
                phase: .connected,
                failure: nil
            )
        )
        let coordinator = ClientToolsSessionCoordinator(
            capabilitySessions: sessions.client,
            defaults: defaultsStore.client
        )

        await coordinator.start()

        let envelope = try await waitForEnvelope(on: transport, matching: .clientToolsUpdated)
        let event = try XCTUnwrap(envelope.decode(ClientToolsUpdatedEvent.self))
        XCTAssertFalse(event.tools_enabled)
        XCTAssertTrue(event.tools.isEmpty)
        XCTAssertTrue(event.use_server_tools)

        await coordinator.stop()
    }
}

private final class DefaultsHarness: @unchecked Sendable {
    private let lock = NSLock()
    private var useTools: Bool
    private var enabledLocalTools: [String]
    private var useServerTools: Bool
    private var useToolsContinuations: [UUID: AsyncStream<Bool?>.Continuation] = [:]
    private var enabledLocalToolsContinuations: [UUID: AsyncStream<[String]?>.Continuation] = [:]
    private var useServerToolsContinuations: [UUID: AsyncStream<Bool?>.Continuation] = [:]

    init(useTools: Bool, enabledLocalTools: [String], useServerTools: Bool) {
        self.useTools = useTools
        self.enabledLocalTools = enabledLocalTools
        self.useServerTools = useServerTools
    }

    nonisolated var client: DefaultsClient {
        DefaultsClient(
            getBool: { [weak self] key in
                guard let self else { return nil }
                if key.rawValue == DefaultsKey<Bool>.useTools.rawValue {
                    return self.currentUseTools()
                }
                guard key.rawValue == DefaultsKey<Bool>.useServerTools.rawValue else { return nil }
                return self.currentUseServerTools()
            },
            setBool: { _, _ in },
            observeBool: { [weak self] key in
                guard let self else {
                    return AsyncStream { $0.finish() }
                }
                if key.rawValue == DefaultsKey<Bool>.useTools.rawValue {
                    return self.observeUseTools()
                }
                guard key.rawValue == DefaultsKey<Bool>.useServerTools.rawValue else {
                    return AsyncStream { continuation in
                        continuation.yield(nil)
                        continuation.finish()
                    }
                }
                return self.observeUseServerTools()
            },
            getInt: { _ in nil },
            setInt: { _, _ in },
            observeInt: { _ in AsyncStream { $0.finish() } },
            getUUID: { _ in nil },
            setUUID: { _, _ in },
            observeUUID: { _ in AsyncStream { $0.finish() } },
            getString: { _ in nil },
            setString: { _, _ in },
            observeString: { _ in AsyncStream { $0.finish() } },
            getStringArray: { [weak self] key in
                guard let self else { return nil }
                guard key.rawValue == DefaultsKey<[String]>.enabledLocalTools.rawValue else { return nil }
                return self.currentEnabledLocalTools()
            },
            setStringArray: { _, _ in },
            observeStringArray: { [weak self] key in
                guard let self else {
                    return AsyncStream { $0.finish() }
                }
                guard key.rawValue == DefaultsKey<[String]>.enabledLocalTools.rawValue else {
                    return AsyncStream { continuation in
                        continuation.yield(nil)
                        continuation.finish()
                    }
                }
                return self.observeEnabledLocalTools()
            }
        )
    }

    func setEnabledLocalTools(_ value: [String]) {
        lock.lock()
        enabledLocalTools = value
        let continuations = enabledLocalToolsContinuations.values
        lock.unlock()
        for continuation in continuations {
            continuation.yield(value)
        }
    }

    private func currentEnabledLocalTools() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return enabledLocalTools
    }

    private func currentUseTools() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return useTools
    }

    private func currentUseServerTools() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return useServerTools
    }

    private func observeEnabledLocalTools() -> AsyncStream<[String]?> {
        AsyncStream { continuation in
            let id = UUID()
            self.lock.lock()
            enabledLocalToolsContinuations[id] = continuation
            let currentValue = enabledLocalTools
            self.lock.unlock()
            continuation.yield(currentValue)
            continuation.onTermination = { @Sendable _ in
                self.removeEnabledLocalToolsContinuation(id)
            }
        }
    }

    private func observeUseTools() -> AsyncStream<Bool?> {
        AsyncStream { continuation in
            let id = UUID()
            self.lock.lock()
            useToolsContinuations[id] = continuation
            let currentValue = useTools
            self.lock.unlock()
            continuation.yield(currentValue)
            continuation.onTermination = { @Sendable _ in
                self.removeUseToolsContinuation(id)
            }
        }
    }

    private func observeUseServerTools() -> AsyncStream<Bool?> {
        AsyncStream { continuation in
            let id = UUID()
            self.lock.lock()
            useServerToolsContinuations[id] = continuation
            let currentValue = useServerTools
            self.lock.unlock()
            continuation.yield(currentValue)
            continuation.onTermination = { @Sendable _ in
                self.removeUseServerToolsContinuation(id)
            }
        }
    }

    private func removeEnabledLocalToolsContinuation(_ id: UUID) {
        lock.lock()
        defer { lock.unlock() }
        enabledLocalToolsContinuations.removeValue(forKey: id)
    }

    private func removeUseToolsContinuation(_ id: UUID) {
        lock.lock()
        defer { lock.unlock() }
        useToolsContinuations.removeValue(forKey: id)
    }

    private func removeUseServerToolsContinuation(_ id: UUID) {
        lock.lock()
        defer { lock.unlock() }
        useServerToolsContinuations.removeValue(forKey: id)
    }
}

private actor CapabilitySessionsHarness {
    nonisolated let state: SessionState
    private let transport: RecordingTransportConnection

    init(transport: RecordingTransportConnection, initialState: SessionState) {
        self.transport = transport
        self.state = initialState
    }

    nonisolated var client: CapabilitySessionsClient {
        CapabilitySessionsClient(
            current: { [weak self] capability in
                guard let self, capability == .llm else { return nil }
                return self.currentState()
            },
            observeStream: { [weak self] capability, replayCurrent in
                guard let self, capability == .llm else {
                    return AsyncStream { $0.finish() }
                }
                return self.observe(replayCurrent: replayCurrent)
            },
            observeHistory: { _ in AsyncStream { $0.finish() } },
            withLlmSession: { [weak self] body in
                guard let self else { return }
                let state = self.currentState()
                guard let provider = state.provider else {
                    throw NSError(domain: "CapabilitySessionsHarness", code: 1)
                }
                let session = LlmSession(
                    snapshot: provider,
                    capability: TestCoordinatorLlmCapability(),
                    policy: SessionPolicy(),
                    sharedTransport: self.transport
                )
                try await body(session, state)
            },
            withSttSession: { _ in },
            withTtsSession: { _ in },
            withHistorySession: { _ in },
            historySessionSnapshot: { nil },
            updateInventory: { _, _ in },
            refreshInventory: { _ in },
            ensurePersistentConnections: { }
        )
    }

    nonisolated private func currentState() -> SessionState {
        state
    }

    nonisolated private func observe(replayCurrent: Bool) -> AsyncStream<SessionState> {
        AsyncStream { continuation in
            if replayCurrent {
                continuation.yield(state)
            }
            continuation.finish()
        }
    }
}

private struct TestCoordinatorLlmCapability: LlmCapability {
    var modelProvisioning: ModelProvisioning? { nil }
    var conversationsFacet: LlmConversationsFacet? { nil }

    func listModels(_ request: LlmModelListRequest) async throws -> [LlmModel] { [] }
    func createResponse(_ request: LlmInferenceRequest) async throws -> LlmResponseResult {
        throw CancellationError()
    }
    func cancelResponse(_ cancellation: LlmResponseCancellation) async throws {}
}

private actor RecordingTransportConnection: TransportConnection {
    let policy = SessionPolicy()
    private var recordedCommands: [TransportCommand] = []

    func send(_ command: TransportCommand) async throws {
        recordedCommands.append(command)
    }

    nonisolated func events() -> AsyncStream<RealtimeSessionEvent> {
        AsyncStream { $0.finish() }
    }

    nonisolated func provisioningEvents() -> AsyncStream<ProvisionEvent> {
        AsyncStream { $0.finish() }
    }

    nonisolated func cancel(id: TransportCancellation) {}

    func shutdown() async {}

    func commands() -> [TransportCommand] {
        recordedCommands
    }
}

private extension TransportCommand {
    var realtimeEnvelope: RealtimeEventEnvelope? {
        guard case let .realtime(envelope) = payload else { return nil }
        return envelope
    }
}

private func waitForEnvelope(
    on transport: RecordingTransportConnection,
    matching type: RealtimeEventType,
    timeout seconds: Double = 2
) async throws -> RealtimeEventEnvelope {
    let clock = ContinuousClock()
    let deadline = clock.now + .seconds(seconds)
    while clock.now < deadline {
        if let envelope = await transport.commands().compactMap(\.realtimeEnvelope).last(where: { $0.type == type }) {
            return envelope
        }
        try await Task.sleep(nanoseconds: 20_000_000)
    }
    XCTFail("Timed out waiting for realtime envelope \(type.rawValue)")
    throw NSError(domain: "ClientToolsSessionCoordinatorTests", code: 1)
}

private func waitForCondition(
    timeout seconds: Double,
    pollInterval nanoseconds: UInt64 = 20_000_000,
    condition: @escaping @Sendable () async -> Bool
) async throws {
    let clock = ContinuousClock()
    let deadline = clock.now + .seconds(seconds)
    while clock.now < deadline {
        if await condition() {
            return
        }
        try await Task.sleep(nanoseconds: nanoseconds)
    }
    XCTFail("Condition was not satisfied before timeout")
}

private func expectedKnownTools(
    locationEnabled: Bool,
    currentDateTimeEnabled: Bool
) -> [ToolDefinitionDTO] {
    [
        ToolDefinitionCatalog.location.definition(enabled: locationEnabled),
        ToolDefinitionCatalog.currentDateTime.definition(enabled: currentDateTimeEnabled)
    ]
}
