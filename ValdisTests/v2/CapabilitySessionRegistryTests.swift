import XCTest
@testable import Valdis

final class CapabilitySessionRegistryTests: XCTestCase {
    func testUpdateSelectionCreatesSessionsOncePerCapability() async throws {
        let llmRecorder = InvocationRecorder<ProviderSnapshot>()
        let sttRecorder = InvocationRecorder<ProviderSnapshot>()
        let ttsRecorder = InvocationRecorder<ProviderSnapshot>()

        let policy = SessionPolicy()
        let sessionRegistry = CapabilitySessionStateRegistry()
        let registry = CapabilitySessionRegistry(
            sessionRegistry: sessionRegistry,
            llmFactory: LlmCapabilityFactory { snapshot in
                await llmRecorder.record(snapshot)
                return (TestLlmCapability(), nil)
            },
            sttFactory: SttCapabilityFactory { snapshot in
                await sttRecorder.record(snapshot)
                return TestSttCapability()
            },
            ttsFactory: TtsCapabilityFactory { snapshot in
                await ttsRecorder.record(snapshot)
                return TestTtsCapability()
            },
            historyFactory: HistoryCapabilityFactory { _ in
                HistorySession(mode: .noop)
            },
            policy: policy
        )

        let selection = CapabilitySessionSelection(
            llm: makeSnapshot(capability: .llm, kind: .ollama, baseURL: "http://ollama.local"),
            stt: makeSnapshot(capability: .stt, kind: .whisper),
            tts: makeSnapshot(capability: .tts, kind: .apple)
        )

        try await registry.updateSelection(selection)

        await assertRecorderCount(llmRecorder, equals: 1)
        await assertRecorderCount(sttRecorder, equals: 1)
        await assertRecorderCount(ttsRecorder, equals: 1)

        try await registry.updateSelection(selection)

        await assertRecorderCount(llmRecorder, equals: 1)
        await assertRecorderCount(sttRecorder, equals: 1)
        await assertRecorderCount(ttsRecorder, equals: 1)

        try await registry.withLlmLease(connectionId: nil) { _ in }
        await registry.withSttSession(connectionId: nil) { _ in }
        await registry.withTtsSession(connectionId: nil) { _ in }

        await assertRecorderCount(llmRecorder, equals: 1)
        await assertRecorderCount(sttRecorder, equals: 1)
        await assertRecorderCount(ttsRecorder, equals: 1)
    }

    func testClearingSelectionResetsCapability() async throws {
        let recorder = InvocationRecorder<ProviderSnapshot>()
        let policy = SessionPolicy()
        let sessionRegistry = CapabilitySessionStateRegistry()
        let registry = CapabilitySessionRegistry(
            sessionRegistry: sessionRegistry,
            llmFactory: LlmCapabilityFactory { snapshot in
                await recorder.record(snapshot)
                return (TestLlmCapability(), nil)
            },
            sttFactory: .unsupported,
            ttsFactory: .unsupported,
            historyFactory: HistoryCapabilityFactory { _ in
                HistorySession(mode: .noop)
            },
            policy: policy
        )

        let snapshot = makeSnapshot(capability: .llm, kind: .ollama, baseURL: "http://ollama.local")
        try await registry.updateSelection(CapabilitySessionSelection(llm: snapshot))
        await assertRecorderCount(recorder, equals: 1)

        try await registry.withLlmLease(connectionId: nil) { _ in }

        try await registry.updateSelection(CapabilitySessionSelection(llm: nil))

        do {
            try await registry.withLlmLease(connectionId: nil) { _ in }
            XCTFail("Expected withLlmLease to throw when selection is cleared")
        } catch let error as CapabilitySessionRegistryError {
            XCTAssertEqual(error, .capabilityNotConfigured(.llm))
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testChangingDescriptorRecreatesSession() async throws {
        let recorder = InvocationRecorder<ProviderSnapshot>()
        let policy = SessionPolicy()
        let sessionRegistry = CapabilitySessionStateRegistry()
        let registry = CapabilitySessionRegistry(
            sessionRegistry: sessionRegistry,
            llmFactory: LlmCapabilityFactory { snapshot in
                await recorder.record(snapshot)
                return (TestLlmCapability(), nil)
            },
            sttFactory: .unsupported,
            ttsFactory: .unsupported,
            historyFactory: HistoryCapabilityFactory { _ in
                HistorySession(mode: .noop)
            },
            policy: policy
        )

        let firstSnapshot = makeSnapshot(capability: .llm, kind: .ollama, baseURL: "http://ollama.local")
        let secondSnapshot = makeSnapshot(capability: .llm, kind: .ollama, baseURL: "http://ollama.backup")

        try await registry.updateSelection(CapabilitySessionSelection(llm: firstSnapshot))
        await assertRecorderCount(recorder, equals: 1)

        try await registry.updateSelection(CapabilitySessionSelection(llm: secondSnapshot))
        await assertRecorderCount(recorder, equals: 2)

        let values = await recorder.values()
        XCTAssertEqual(values.first, firstSnapshot)
        XCTAssertEqual(values.last, secondSnapshot)
    }

    func testResetAfterFailureRecreatesSession() async throws {
        let recorder = InvocationRecorder<ProviderSnapshot>()
        let policy = SessionPolicy()
        let sessionRegistry = CapabilitySessionStateRegistry()
        let registry = CapabilitySessionRegistry(
            sessionRegistry: sessionRegistry,
            llmFactory: LlmCapabilityFactory { snapshot in
                await recorder.record(snapshot)
                return (TestLlmCapability(), nil)
            },
            sttFactory: .unsupported,
            ttsFactory: .unsupported,
            historyFactory: HistoryCapabilityFactory { _ in
                HistorySession(mode: .noop)
            },
            policy: policy
        )

        let snapshot = makeSnapshot(capability: .llm, kind: .ollama, baseURL: "http://ollama.local")
        try await registry.updateSelection(CapabilitySessionSelection(llm: snapshot))

        await assertRecorderCount(recorder, equals: 1)

        try await registry.withLlmLease(connectionId: nil) { _ in }

        await registry.reset(capability: .llm)

        try await registry.updateSelection(CapabilitySessionSelection(llm: snapshot))
        try await registry.withLlmLease(connectionId: nil) { _ in }

        await assertRecorderCount(recorder, equals: 2)
        let recordedSnapshots = await recorder.values()
        XCTAssertEqual(recordedSnapshots.last, snapshot)
    }

    func testMultipleResetsRecreateSessionEachTime() async throws {
        let recorder = InvocationRecorder<ProviderSnapshot>()
        let policy = SessionPolicy()
        let sessionRegistry = CapabilitySessionStateRegistry()
        let registry = CapabilitySessionRegistry(
            sessionRegistry: sessionRegistry,
            llmFactory: LlmCapabilityFactory { snapshot in
                await recorder.record(snapshot)
                return (TestLlmCapability(), nil)
            },
            sttFactory: .unsupported,
            ttsFactory: .unsupported,
            historyFactory: HistoryCapabilityFactory { _ in
                HistorySession(mode: .noop)
            },
            policy: policy
        )

        let snapshot = makeSnapshot(capability: .llm, kind: .ollama, baseURL: "http://ollama.local")
        try await registry.updateSelection(CapabilitySessionSelection(llm: snapshot))

        try await registry.withLlmLease(connectionId: nil) { _ in }
        await assertRecorderCount(recorder, equals: 1)

        await registry.reset(capability: .llm)
        try await registry.updateSelection(CapabilitySessionSelection(llm: snapshot))
        try await registry.withLlmLease(connectionId: nil) { _ in }
        await assertRecorderCount(recorder, equals: 2)

        await registry.reset(capability: .llm)
        try await registry.updateSelection(CapabilitySessionSelection(llm: snapshot))
        try await registry.withLlmLease(connectionId: nil) { _ in }
        await assertRecorderCount(recorder, equals: 3)

        let snapshots = await recorder.values()
        XCTAssertEqual(snapshots.count, 3)
        XCTAssertTrue(snapshots.allSatisfy { $0 == snapshot })
    }

    func testLlmLeaseProvidesStateAndToken() async throws {
        let policy = SessionPolicy()
        let sessionRegistry = CapabilitySessionStateRegistry()
        let registry = CapabilitySessionRegistry(
            sessionRegistry: sessionRegistry,
            llmFactory: LlmCapabilityFactory { _ in (TestLlmCapability(), nil) },
            sttFactory: .unsupported,
            ttsFactory: .unsupported,
            historyFactory: HistoryCapabilityFactory { _ in HistorySession(mode: .noop) },
            policy: policy
        )

        let snapshot = makeSnapshot(capability: .llm, kind: .ollama, baseURL: "http://ollama.local")
        try await registry.updateSelection(CapabilitySessionSelection(llm: snapshot))

        try await registry.withLlmLease(connectionId: nil) { _ in }

        for _ in 0..<10 {
            let state = await sessionRegistry.currentState(for: .llm)
            if state.phase == .connected { break }
            try await Task.sleep(nanoseconds: 20_000_000)
        }

        let firstToken = try await registry.withLlmLease(connectionId: nil) { lease in
            XCTAssertEqual(lease.state.capability, .llm)
            XCTAssertEqual(lease.state.provider?.id, snapshot.id)
            XCTAssertEqual(lease.token.capability, .llm)
            XCTAssertEqual(lease.token.connectionId, lease.state.connectionId)
            XCTAssertEqual(lease.state.phase, .connected)
            return lease.token
        }

        let secondToken = try await registry.withLlmLease(connectionId: firstToken.connectionId) { lease in
            XCTAssertEqual(lease.state.provider?.id, snapshot.id)
            return lease.token
        }

        XCTAssertNotEqual(firstToken.leaseId, secondToken.leaseId)
    }

    func testLeaseBarrierWaitsBeforeSwitchingProvider() async throws {
        let policy = SessionPolicy()
        let sessionRegistry = CapabilitySessionStateRegistry()
        let registry = CapabilitySessionRegistry(
            sessionRegistry: sessionRegistry,
            llmFactory: LlmCapabilityFactory { _ in (TestLlmCapability(), nil) },
            sttFactory: .unsupported,
            ttsFactory: .unsupported,
            historyFactory: HistoryCapabilityFactory { _ in HistorySession(mode: .noop) },
            policy: policy
        )

        let snapshot = makeSnapshot(capability: .llm, kind: .ollama, baseURL: "http://ollama.local")
        try await registry.updateSelection(CapabilitySessionSelection(llm: snapshot))

        try await registry.withLlmLease(connectionId: nil) { _ in }

        let connected = await awaitState(sessionRegistry, capability: .llm) { state in
            state.phase == .connected && state.provider?.id == snapshot.id
        }
        XCTAssertTrue(connected)

        let gate = LeaseGate()
        let leaseTask = Task {
            try await registry.withLlmLease(connectionId: nil) { _ in
                await gate.markHeld()
                await gate.waitForRelease()
            }
        }

        await gate.waitUntilHeld()

        let teardownTask = Task {
            try await registry.updateSelection(CapabilitySessionSelection(llm: nil))
        }

        try await Task.sleep(nanoseconds: 20_000_000)
        let midState = await sessionRegistry.currentState(for: .llm)
        XCTAssertEqual(midState.phase, .connected)

        await gate.release()

        try await leaseTask.value
        try await teardownTask.value

        let idle = await awaitState(sessionRegistry, capability: .llm) { state in
            state.provider == nil && state.phase == .idle
        }
        XCTAssertTrue(idle)
    }

    func testPeriodicProbeRunsForConnectedSession() async throws {
        let capability = CountingLlmCapability()
        let policy = SessionPolicy(periodicProbeInterval: .milliseconds(50))
        let sessionRegistry = CapabilitySessionStateRegistry()
        let registry = CapabilitySessionRegistry(
            sessionRegistry: sessionRegistry,
            llmFactory: LlmCapabilityFactory { _ in (capability, nil) },
            sttFactory: .unsupported,
            ttsFactory: .unsupported,
            historyFactory: HistoryCapabilityFactory { _ in HistorySession(mode: .noop) },
            policy: policy
        )

        let snapshot = makeSnapshot(capability: .llm, kind: .ollama, baseURL: "http://ollama.local")

        try await registry.updateSelection(CapabilitySessionSelection(llm: snapshot))

        try await registry.withLlmLease(connectionId: nil) { _ in }

        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(2)
        while clock.now < deadline {
            let count = await capability.count()
            if count >= 2 {
                break
            }
            try await Task.sleep(for: .milliseconds(20))
        }

        let finalCount = await capability.count()
        XCTAssertGreaterThanOrEqual(finalCount, 2)
    }

    func testPeriodicProbeFailureForcesReconnect() async throws {
        let capability = CountingLlmCapability(failureIndices: [2])
        let policy = SessionPolicy(periodicProbeInterval: .milliseconds(50))
        let sessionRegistry = CapabilitySessionStateRegistry()
        let registry = CapabilitySessionRegistry(
            sessionRegistry: sessionRegistry,
            llmFactory: LlmCapabilityFactory { _ in (capability, nil) },
            sttFactory: .unsupported,
            ttsFactory: .unsupported,
            historyFactory: HistoryCapabilityFactory { _ in HistorySession(mode: .noop) },
            policy: policy
        )

        let snapshot = makeSnapshot(capability: .llm, kind: .ollama, baseURL: "http://ollama.local")

        try await registry.updateSelection(CapabilitySessionSelection(llm: snapshot))

        try await registry.withLlmLease(connectionId: nil) { _ in }

        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(3)
        var reconnected = false

        while clock.now < deadline {
            let count = await capability.count()
            let state = await sessionRegistry.currentState(for: .llm)
            if count >= 3, state.phase == .connected {
                reconnected = true
                break
            }
            try await Task.sleep(for: .milliseconds(20))
        }

        XCTAssertTrue(reconnected, "Expected periodic probe failure to trigger reconnect and return to connected phase")
    }

    func testEventsEmitDescriptorChangesAndDisconnects() async throws {
        let policy = SessionPolicy()
        let sessionRegistry = CapabilitySessionStateRegistry()
        let registry = CapabilitySessionRegistry(
            sessionRegistry: sessionRegistry,
            llmFactory: LlmCapabilityFactory { _ in (TestLlmCapability(), nil) },
            sttFactory: .unsupported,
            ttsFactory: .unsupported,
            historyFactory: HistoryCapabilityFactory { _ in
                HistorySession(mode: .noop)
            },
            policy: policy
        )

        let initialHistoryState = await sessionRegistry.currentState(for: .history)
        XCTAssertNil(initialHistoryState.provider)

        let providerID = UUID()
        let snapshot = makeSnapshot(
            capability: .llm,
            kind: .serverBacked,
            baseURL: "wss://example.com",
            id: providerID
        )
        let historySnapshot = makeSnapshot(
            capability: .history,
            kind: .serverBacked,
            baseURL: "wss://example.com",
            id: providerID
        )
        try await registry.updateSelection(CapabilitySessionSelection(llm: snapshot))

        let historyConnected = await awaitState(sessionRegistry, capability: .history) { state in
            state.provider == historySnapshot
        }
        XCTAssertTrue(historyConnected)

        let hookExpectation = expectation(description: "history disconnect hook")
        let hookToken = await sessionRegistry.addBeforeDisconnectHook(capability: .history) {
            hookExpectation.fulfill()
        }
        XCTAssertNotNil(hookToken)

        try await registry.updateSelection(CapabilitySessionSelection(llm: nil))

        await fulfillment(of: [hookExpectation], timeout: 1)

        let historyCleared = await awaitState(sessionRegistry, capability: .history) { state in
            state.provider == nil && state.phase == .idle
        }
        XCTAssertTrue(historyCleared)

        let llmCleared = await awaitState(sessionRegistry, capability: .llm) { state in
            state.provider == nil && state.phase == .idle
        }
        XCTAssertTrue(llmCleared)
    }

    func testResetPublishesBeforeDisconnectEvent() async throws {
        let policy = SessionPolicy()
        let sessionRegistry = CapabilitySessionStateRegistry()
        let registry = CapabilitySessionRegistry(
            sessionRegistry: sessionRegistry,
            llmFactory: LlmCapabilityFactory { _ in (TestLlmCapability(), nil) },
            sttFactory: .unsupported,
            ttsFactory: .unsupported,
            historyFactory: HistoryCapabilityFactory { _ in
                HistorySession(mode: .noop)
            },
            policy: policy
        )

        let providerID = UUID()
        let snapshot = makeSnapshot(
            capability: .llm,
            kind: .serverBacked,
            baseURL: "wss://example.com",
            id: providerID
        )
        let historySnapshot = makeSnapshot(
            capability: .history,
            kind: .serverBacked,
            baseURL: "wss://example.com",
            id: providerID
        )

        try await registry.updateSelection(CapabilitySessionSelection(llm: snapshot))


        let historyConnected = await awaitState(sessionRegistry, capability: .history) { state in
            state.provider == historySnapshot
        }
        XCTAssertTrue(historyConnected)

        let hookExpectation = expectation(description: "history reset hook")
        let hookToken = await sessionRegistry.addBeforeDisconnectHook(capability: .history) {
            hookExpectation.fulfill()
        }
        XCTAssertNotNil(hookToken)

        await registry.reset(capability: .llm)

        await fulfillment(of: [hookExpectation], timeout: 1)

        let historyCleared = await awaitState(sessionRegistry, capability: .history) { state in
            state.provider == nil && state.phase == .idle
        }
        XCTAssertTrue(historyCleared)

        let llmCleared = await awaitState(sessionRegistry, capability: .llm) { state in
            state.provider == nil && state.phase == .idle
        }
        XCTAssertTrue(llmCleared)

        try await registry.updateSelection(CapabilitySessionSelection(llm: snapshot))
        try await registry.withLlmLease(connectionId: nil) { _ in }
    }

    func testHistoryNoopDoesNotStartSession() async throws {
        let historyRecorder = InvocationRecorder<ProviderSnapshot>()
        let sessionRegistry = CapabilitySessionStateRegistry()
        let registry = CapabilitySessionRegistry(
            sessionRegistry: sessionRegistry,
            llmFactory: .unsupported,
            sttFactory: .unsupported,
            ttsFactory: .unsupported,
            historyFactory: HistoryCapabilityFactory { snapshot in
                await historyRecorder.record(snapshot)
                return HistorySession(mode: .noop)
            },
            policy: SessionPolicy()
        )

        let snapshot = makeSnapshot(capability: .history, kind: .apple)

        try await registry.updateSelection(CapabilitySessionSelection(history: snapshot))

        let noopReached = await awaitState(sessionRegistry, capability: .history) { state in
            state.phase == .noop && state.provider?.id == snapshot.id && state.connectionId == nil
        }
        XCTAssertTrue(noopReached)

        await assertRecorderCount(historyRecorder, equals: 0)
    }

    func testTransportEventsUpdateSessionState() async {
        let sessionRegistry = CapabilitySessionStateRegistry()
        let registry = CapabilitySessionRegistry(
            sessionRegistry: sessionRegistry,
            llmFactory: .unsupported,
            sttFactory: .unsupported,
            ttsFactory: .unsupported,
            historyFactory: HistoryCapabilityFactory { _ in
                HistorySession(mode: .noop)
            },
            policy: SessionPolicy()
        )

        let connectionId = UUID()
        await registry.updateState(for: .llm) { state in
            state.connectionId = connectionId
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
            connectionId: connectionId,
            event: .connected
        )

        var current = await sessionRegistry.currentState(for: .llm)
        XCTAssertEqual(current.phase, .connected)
        XCTAssertNil(current.failure)

        await registry.handleTransportEvent(
            capability: .llm,
            connectionId: connectionId,
            event: .disconnected(RealtimeSessionDisconnection(reason: "network jitter", willRetry: true))
        )

        current = await sessionRegistry.currentState(for: .llm)
        XCTAssertEqual(current.phase, .connecting)
        XCTAssertEqual(current.failure?.message, "network jitter")

        await registry.handleTransportEvent(
            capability: .llm,
            connectionId: connectionId,
            event: .disconnected(RealtimeSessionDisconnection(reason: "fatal drop", willRetry: false))
        )

        current = await sessionRegistry.currentState(for: .llm)
        XCTAssertEqual(current.phase, .failed)
        XCTAssertEqual(current.failure?.message, "fatal drop")

        await registry.handleTransportEvent(
            capability: .llm,
            connectionId: connectionId,
            event: .failure(RealtimeSessionFailure(error: RealtimeErrorPayload(message: "codec failure")))
        )

        current = await sessionRegistry.currentState(for: .llm)
        XCTAssertEqual(current.phase, .failed)
        XCTAssertEqual(current.failure?.message, "codec failure")
    }

    func testTransportReconnectTriggersHandshake() async throws {
        let capability = CountingLlmCapability()
        let llmFactory = LlmCapabilityFactory { _ in
            (capability, nil)
        }
        let sessionRegistry = CapabilitySessionStateRegistry()
        let registry = CapabilitySessionRegistry(
            sessionRegistry: sessionRegistry,
            llmFactory: llmFactory,
            sttFactory: .unsupported,
            ttsFactory: .unsupported,
            historyFactory: HistoryCapabilityFactory { _ in
                HistorySession(mode: .noop)
            },
            policy: SessionPolicy()
        )

        let snapshot = makeSnapshot(
            capability: .llm,
            kind: .serverBacked,
            baseURL: "https://example.com"
        )

        try await registry.updateSelection(CapabilitySessionSelection(llm: snapshot))
        let connected = await awaitState(sessionRegistry, capability: .llm) { $0.phase == .connected }
        XCTAssertTrue(connected)
        let initialCount = await capability.count()
        XCTAssertEqual(initialCount, 1)

        let connectionId = await sessionRegistry.currentState(for: .llm).connectionId
        XCTAssertNotNil(connectionId)
        guard let connectionId else { return }

        await registry.handleTransportEvent(
            capability: .llm,
            connectionId: connectionId,
            event: .disconnected(RealtimeSessionDisconnection(reason: nil, willRetry: true))
        )

        await registry.handleTransportEvent(
            capability: .llm,
            connectionId: connectionId,
            event: .connected
        )

        let reconnectCount = await capability.count()
        XCTAssertEqual(reconnectCount, 2)
    }

    func testLlmPeriodicProbeFailureEmitsSyntheticDisconnection() async {
        let sessionRegistry = CapabilitySessionStateRegistry()
        let registry = CapabilitySessionRegistry(
            sessionRegistry: sessionRegistry,
            llmFactory: .unsupported,
            sttFactory: .unsupported,
            ttsFactory: .unsupported,
            historyFactory: HistoryCapabilityFactory { _ in
                HistorySession(mode: .noop)
            },
            policy: SessionPolicy()
        )

        let snapshot = makeSnapshot(
            capability: .llm,
            kind: .serverBacked,
            baseURL: "wss://example.com"
        )
        let connectionId = UUID()

        await registry.updateState(for: .llm) { state in
            state.connectionId = connectionId
            state.provider = snapshot
            state.phase = .connected
            state.failure = nil
        }

        let session = LlmSession(
            snapshot: snapshot,
            capability: TestLlmCapability(),
            policy: SessionPolicy()
        )

        await registry._testInjectLlmConnection(
            snapshot: snapshot,
            connectionId: connectionId,
            session: session
        )

        await registry.handleLlmPeriodicProbeFailure(
            connectionId: connectionId,
            session: session,
            snapshot: snapshot,
            error: ProviderError.operationFailed("probe failed")
        )

        let current = await sessionRegistry.currentState(for: .llm)
        XCTAssertEqual(current.phase, .connecting)
        XCTAssertEqual(current.failure?.message, "probe failed")

        let activeConnection = await registry._testCurrentLlmConnectionId()
        XCTAssertNil(activeConnection)
    }

    private func assertRecorderCount<Value: Sendable>(
        _ recorder: InvocationRecorder<Value>,
        equals expected: Int,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async {
        let clock = ContinuousClock()
        let deadline = clock.now + .milliseconds(100)
        while clock.now < deadline {
            let count = await recorder.count()
            if count == expected {
                XCTAssertEqual(count, expected, file: file, line: line)
                return
            }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        let count = await recorder.count()
        XCTAssertEqual(count, expected, file: file, line: line)
    }
}

private func makeSnapshot(
    capability: Capability,
    kind: ProviderKind,
    baseURL: String = "",
    authKind: AuthKind = .none,
    keychainRef: String = "",
    credentials: String? = nil,
    label: String? = nil,
    id: UUID = UUID(),
    updatedAt: Date = Date(timeIntervalSince1970: 0)
) -> ProviderSnapshot {
    ProviderSnapshot(
        id: id,
        capability: capability,
        kind: kind,
        label: label ?? kind.label,
        baseURL: baseURL,
        authKind: authKind,
        keychainRef: keychainRef,
        credentials: credentials,
        updatedAt: updatedAt
    )
}

private actor InvocationRecorder<Value: Sendable> {
    private var storage: [Value] = []

    func record(_ value: Value) {
        storage.append(value)
    }

    func count() -> Int {
        storage.count
    }

    func values() -> [Value] {
        storage
    }
}

private actor LeaseGate {
    private var holdWaiters: [CheckedContinuation<Void, Never>] = []
    private var releaseWaiters: [CheckedContinuation<Void, Never>] = []
    private var holdCount = 0
    private var isReleased = false

    func waitUntilHeld() async {
        if holdCount > 0 {
            return
        }
        await withCheckedContinuation { continuation in
            holdWaiters.append(continuation)
        }
    }

    func markHeld() {
        guard isReleased == false else { return }
        holdCount += 1
        for continuation in holdWaiters {
            continuation.resume()
        }
        holdWaiters.removeAll()
    }

    func waitForRelease() async {
        if isReleased {
            return
        }
        await withCheckedContinuation { continuation in
            releaseWaiters.append(continuation)
        }
    }

    func release() {
        guard isReleased == false else { return }
        isReleased = true
        if holdCount > 0 {
            holdCount -= 1
        }
        for continuation in releaseWaiters {
            continuation.resume()
        }
        releaseWaiters.removeAll()
    }
}

private func awaitState(
    _ registry: CapabilitySessionStateRegistry,
    capability: Capability,
    timeoutNanoseconds: UInt64 = 5_000_000_000,
    predicate: @escaping (SessionState) -> Bool
) async -> Bool {
    let clock = ContinuousClock()
    let deadline = clock.now + .nanoseconds(Int(timeoutNanoseconds))

    while clock.now < deadline {
        let state = await registry.currentState(for: capability)
        if predicate(state) {
            return true
        }
        do {
            try await Task.sleep(nanoseconds: 50_000_000)
        } catch {
            return false
        }
    }

    return false
}

extension CapabilitySessionRegistry {
    func _testInjectLlmConnection(
        snapshot: ProviderSnapshot,
        connectionId: UUID,
        session: LlmSession
    ) async {
        llmConnection = ConnectionEntry(
            snapshot: snapshot,
            connectionId: connectionId,
            sessionTask: Task { session },
            session: session
        )
    }

    func _testCurrentLlmConnectionId() async -> UUID? {
        llmConnection?.connectionId
    }
}

private final class CountingLlmCapability: LlmCapability, @unchecked Sendable {
    enum CountingError: Error {
        case probeFailed
    }

    var modelProvisioning: ModelProvisioning? { nil }
    var conversationsFacet: LlmConversationsFacet? { nil }

    private actor Storage {
        var listModelsCount = 0
        let failureIndices: Set<Int>

        init(failureIndices: Set<Int>) {
            self.failureIndices = failureIndices
        }

        func registerCall() throws {
            listModelsCount += 1
            if failureIndices.contains(listModelsCount) {
                throw CountingError.probeFailed
            }
        }

        func currentCount() -> Int {
            listModelsCount
        }
    }

    private let storage: Storage

    init(failureIndices: Set<Int> = []) {
        storage = Storage(failureIndices: failureIndices)
    }

    func listModels(_ request: LlmModelListRequest) async throws -> [String] {
        try await storage.registerCall()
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

    func count() async -> Int {
        await storage.currentCount()
    }
}

private struct TestLlmCapability: LlmCapability {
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

private struct TestSttCapability: SttCapability {
    var modelProvisioning: ModelProvisioning? { nil }

    func listModels(_ request: SttModelListRequest) async throws {}
    func startTranscribe(_ request: SttTranscriptionRequest) async throws {}
    func endTranscribe(transcriptionID: UUID) async throws {}
    func events() -> AsyncStream<SttSessionEvent> {
        AsyncStream { continuation in
            continuation.finish()
        }
    }
}

private struct TestTtsCapability: TtsCapability {
    var modelProvisioning: ModelProvisioning? { nil }

    func listModels(_ request: TtsModelListRequest) async throws {}
    func startSynthesis(_ request: TtsSynthesisRequest) async throws {}
    func cancelSynthesis(_ cancellation: TtsSynthesisCancellation) async throws {}
    func events() -> AsyncStream<TtsSessionEvent> {
        AsyncStream { continuation in
            continuation.finish()
        }
    }
}
