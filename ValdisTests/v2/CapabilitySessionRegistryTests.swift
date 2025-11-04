import XCTest
@testable import Valdis

final class CapabilitySessionRegistryTests: XCTestCase {
    func testUpdateSelectionCreatesSessionsOncePerCapability() async throws {
        let llmRecorder = InvocationRecorder<ProviderDescriptor>()
        let sttRecorder = InvocationRecorder<ProviderDescriptor>()
        let ttsRecorder = InvocationRecorder<ProviderDescriptor>()

        let policy = SessionPolicy()
        let sessionRegistry = CapabilitySessionStateRegistry()
        let registry = CapabilitySessionRegistry(
            sessionRegistry: sessionRegistry,
            llmFactory: LlmCapabilityFactory { descriptor in
                await llmRecorder.record(descriptor)
                return TestLlmCapability()
            },
            sttFactory: SttCapabilityFactory { descriptor in
                await sttRecorder.record(descriptor)
                return TestSttCapability()
            },
            ttsFactory: TtsCapabilityFactory { descriptor in
                await ttsRecorder.record(descriptor)
                return TestTtsCapability()
            },
            historyFactory: HistoryCapabilityFactory { _ in
                HistorySession(mode: .noop)
            },
            policy: policy
        )

        let llmDescriptor = ProviderDescriptor(id: UUID(), kind: .ollama, baseURL: "http://ollama.local")
        let sttDescriptor = ProviderDescriptor(id: UUID(), kind: .whisper)
        let ttsDescriptor = ProviderDescriptor(id: UUID(), kind: .apple)

        let selection = CapabilitySessionSelection(
            llm: makeSnapshot(from: llmDescriptor, capability: .llm),
            stt: makeSnapshot(from: sttDescriptor, capability: .stt),
            tts: makeSnapshot(from: ttsDescriptor, capability: .tts)
        )

        try await registry.updateSelection(selection)

        await assertRecorderCount(llmRecorder, equals: 1)
        await assertRecorderCount(sttRecorder, equals: 1)
        await assertRecorderCount(ttsRecorder, equals: 1)

        try await registry.updateSelection(selection)

        await assertRecorderCount(llmRecorder, equals: 1)
        await assertRecorderCount(sttRecorder, equals: 1)
        await assertRecorderCount(ttsRecorder, equals: 1)

        _ = try await registry.llmSession()
        _ = try await registry.sttSession()
        _ = try await registry.ttsSession()

        await assertRecorderCount(llmRecorder, equals: 1)
        await assertRecorderCount(sttRecorder, equals: 1)
        await assertRecorderCount(ttsRecorder, equals: 1)
    }

    func testClearingSelectionResetsCapability() async throws {
        let recorder = InvocationRecorder<ProviderDescriptor>()
        let policy = SessionPolicy()
        let sessionRegistry = CapabilitySessionStateRegistry()
        let registry = CapabilitySessionRegistry(
            sessionRegistry: sessionRegistry,
            llmFactory: LlmCapabilityFactory { descriptor in
                await recorder.record(descriptor)
                return TestLlmCapability()
            },
            sttFactory: .unsupported,
            ttsFactory: .unsupported,
            historyFactory: HistoryCapabilityFactory { _ in
                HistorySession(mode: .noop)
            },
            policy: policy
        )

        let descriptor = ProviderDescriptor(id: UUID(), kind: .ollama, baseURL: "http://ollama.local")
        let snapshot = makeSnapshot(from: descriptor, capability: .llm)
        try await registry.updateSelection(CapabilitySessionSelection(llm: snapshot))
        await assertRecorderCount(recorder, equals: 1)

        _ = try await registry.llmSession()

        try await registry.updateSelection(CapabilitySessionSelection(llm: nil))

        do {
            _ = try await registry.llmSession()
            XCTFail("Expected llmSession() to throw when selection is cleared")
        } catch let error as CapabilitySessionRegistryError {
            XCTAssertEqual(error, .capabilityNotConfigured(.llm))
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testChangingDescriptorRecreatesSession() async throws {
        let recorder = InvocationRecorder<ProviderDescriptor>()
        let policy = SessionPolicy()
        let sessionRegistry = CapabilitySessionStateRegistry()
        let registry = CapabilitySessionRegistry(
            sessionRegistry: sessionRegistry,
            llmFactory: LlmCapabilityFactory { descriptor in
                await recorder.record(descriptor)
                return TestLlmCapability()
            },
            sttFactory: .unsupported,
            ttsFactory: .unsupported,
            historyFactory: HistoryCapabilityFactory { _ in
                HistorySession(mode: .noop)
            },
            policy: policy
        )

        let first = ProviderDescriptor(id: UUID(), kind: .ollama, baseURL: "http://ollama.local")
        let second = ProviderDescriptor(id: UUID(), kind: .ollama, baseURL: "http://ollama.backup")
        let firstSnapshot = makeSnapshot(from: first, capability: .llm)
        let secondSnapshot = makeSnapshot(from: second, capability: .llm)

        try await registry.updateSelection(CapabilitySessionSelection(llm: firstSnapshot))
        await assertRecorderCount(recorder, equals: 1)

        try await registry.updateSelection(CapabilitySessionSelection(llm: secondSnapshot))
        await assertRecorderCount(recorder, equals: 2)

        let values = await recorder.values()
        XCTAssertEqual(values.first, first)
        XCTAssertEqual(values.last, second)
    }

    func testResetAfterFailureRecreatesSession() async throws {
        let recorder = InvocationRecorder<ProviderDescriptor>()
        let policy = SessionPolicy()
        let sessionRegistry = CapabilitySessionStateRegistry()
        let registry = CapabilitySessionRegistry(
            sessionRegistry: sessionRegistry,
            llmFactory: LlmCapabilityFactory { descriptor in
                await recorder.record(descriptor)
                return TestLlmCapability()
            },
            sttFactory: .unsupported,
            ttsFactory: .unsupported,
            historyFactory: HistoryCapabilityFactory { _ in
                HistorySession(mode: .noop)
            },
            policy: policy
        )

        let descriptor = ProviderDescriptor(id: UUID(), kind: .ollama, baseURL: "http://ollama.local")
        let snapshot = makeSnapshot(from: descriptor, capability: .llm)
        try await registry.updateSelection(CapabilitySessionSelection(llm: snapshot))

        await assertRecorderCount(recorder, equals: 1)

        _ = try await registry.llmSession()

        await registry.reset(capability: .llm)

        _ = try await registry.llmSession()

        await assertRecorderCount(recorder, equals: 2)
        let recordedDescriptors = await recorder.values()
        XCTAssertEqual(recordedDescriptors.last, descriptor)
    }

    func testMultipleResetsRecreateSessionEachTime() async throws {
        let recorder = InvocationRecorder<ProviderDescriptor>()
        let policy = SessionPolicy()
        let sessionRegistry = CapabilitySessionStateRegistry()
        let registry = CapabilitySessionRegistry(
            sessionRegistry: sessionRegistry,
            llmFactory: LlmCapabilityFactory { descriptor in
                await recorder.record(descriptor)
                return TestLlmCapability()
            },
            sttFactory: .unsupported,
            ttsFactory: .unsupported,
            historyFactory: HistoryCapabilityFactory { _ in
                HistorySession(mode: .noop)
            },
            policy: policy
        )

        let descriptor = ProviderDescriptor(id: UUID(), kind: .ollama, baseURL: "http://ollama.local")
        let snapshot = makeSnapshot(from: descriptor, capability: .llm)
        try await registry.updateSelection(CapabilitySessionSelection(llm: snapshot))

        _ = try await registry.llmSession()
        await assertRecorderCount(recorder, equals: 1)

        await registry.reset(capability: .llm)
        _ = try await registry.llmSession()
        await assertRecorderCount(recorder, equals: 2)

        await registry.reset(capability: .llm)
        _ = try await registry.llmSession()
        await assertRecorderCount(recorder, equals: 3)

        let descriptors = await recorder.values()
        XCTAssertEqual(descriptors.count, 3)
        XCTAssertTrue(descriptors.allSatisfy { $0 == descriptor })
    }

    func testPeriodicProbeRunsForConnectedSession() async throws {
        let capability = CountingLlmCapability()
        let policy = SessionPolicy(periodicProbeInterval: .milliseconds(50))
        let sessionRegistry = CapabilitySessionStateRegistry()
        let registry = CapabilitySessionRegistry(
            sessionRegistry: sessionRegistry,
            llmFactory: LlmCapabilityFactory { _ in capability },
            sttFactory: .unsupported,
            ttsFactory: .unsupported,
            historyFactory: HistoryCapabilityFactory { _ in HistorySession(mode: .noop) },
            policy: policy
        )

        let descriptor = ProviderDescriptor(id: UUID(), kind: .ollama, baseURL: "http://ollama.local")
        let snapshot = makeSnapshot(from: descriptor, capability: .llm)

        try await registry.updateSelection(CapabilitySessionSelection(llm: snapshot))

        _ = try await registry.llmSession()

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
            llmFactory: LlmCapabilityFactory { _ in capability },
            sttFactory: .unsupported,
            ttsFactory: .unsupported,
            historyFactory: HistoryCapabilityFactory { _ in HistorySession(mode: .noop) },
            policy: policy
        )

        let descriptor = ProviderDescriptor(id: UUID(), kind: .ollama, baseURL: "http://ollama.local")
        let snapshot = makeSnapshot(from: descriptor, capability: .llm)

        try await registry.updateSelection(CapabilitySessionSelection(llm: snapshot))

        _ = try await registry.llmSession()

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
            llmFactory: LlmCapabilityFactory { _ in TestLlmCapability() },
            sttFactory: .unsupported,
            ttsFactory: .unsupported,
            historyFactory: HistoryCapabilityFactory { _ in
                HistorySession(mode: .noop)
            },
            policy: policy
        )

        let initialHistoryState = await sessionRegistry.currentState(for: .history)
        XCTAssertNil(initialHistoryState.provider)

        let descriptor = ProviderDescriptor(
            id: UUID(),
            kind: .serverBacked,
            baseURL: "wss://example.com"
        )
        let snapshot = makeSnapshot(from: descriptor, capability: .llm)
        let historySnapshot = makeSnapshot(from: descriptor, capability: .history)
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
            llmFactory: LlmCapabilityFactory { _ in TestLlmCapability() },
            sttFactory: .unsupported,
            ttsFactory: .unsupported,
            historyFactory: HistoryCapabilityFactory { _ in
                HistorySession(mode: .noop)
            },
            policy: policy
        )

        let descriptor = ProviderDescriptor(
            id: UUID(),
            kind: .serverBacked,
            baseURL: "wss://example.com"
        )
        let snapshot = makeSnapshot(from: descriptor, capability: .llm)
        let historySnapshot = makeSnapshot(from: descriptor, capability: .history)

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

        _ = try await registry.llmSession()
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

        let descriptor = ProviderDescriptor(id: UUID(), kind: .apple)
        let snapshot = makeSnapshot(from: descriptor, capability: .history)

        try await registry.updateSelection(CapabilitySessionSelection(history: snapshot))

        let noopReached = await awaitState(sessionRegistry, capability: .history) { state in
            state.phase == .noop && state.provider?.id == snapshot.id && state.connectionId == nil
        }
        XCTAssertTrue(noopReached)

        await assertRecorderCount(historyRecorder, equals: 0)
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
    from descriptor: ProviderDescriptor,
    capability: Capability,
    label: String? = nil,
    updatedAt: Date = Date(timeIntervalSince1970: 0)
) -> ProviderSnapshot {
    ProviderSnapshot(
        id: descriptor.id,
        capability: capability,
        kind: descriptor.kind,
        label: label ?? descriptor.kind.label,
        baseURL: descriptor.baseURL,
        authKind: descriptor.authKind,
        keychainRef: descriptor.keychainRef,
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

    func listModels(_ request: LlmModelListRequest) async throws {
        try await storage.registerCall()
    }

    func createResponse(_ request: LlmInferenceRequest) async throws {}

    func cancelResponse(_ cancellation: LlmResponseCancellation) async throws {}

    func events() -> AsyncStream<LlmSessionEvent> {
        AsyncStream { continuation in
            continuation.finish()
        }
    }

    func count() async -> Int {
        await storage.currentCount()
    }
}

private struct TestLlmCapability: LlmCapability {
    var modelProvisioning: ModelProvisioning? { nil }
    var conversationsFacet: LlmConversationsFacet? { nil }

    func listModels(_ request: LlmModelListRequest) async throws {}
    func createResponse(_ request: LlmInferenceRequest) async throws {}
    func cancelResponse(_ cancellation: LlmResponseCancellation) async throws {}
    func events() -> AsyncStream<LlmSessionEvent> {
        AsyncStream { continuation in
            continuation.finish()
        }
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
