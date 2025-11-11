import ComposableArchitecture
import Foundation
import XCTest

@testable import Valdis

@MainActor
final class SetupValidityFeatureTests: XCTestCase {
    func testTaskSubscribesToCapabilityChanges() async {
        let eventPair = AsyncStream<CapabilityEvent>.makeStream(bufferingPolicy: .unbounded)
        let store = TestStore(initialState: SetupValidityFeature.State()) {
            SetupValidityFeature()
        } withDependencies: {
            $0.capabilityStoreDependency = .mock(entries: [:])
            $0.sessionStateStore = .mock()
            $0.capabilityEvents = .test(subscribe: { eventPair.stream })
        }
        store.exhaustivity = .off

        await store.send(.task) {
            $0.isObserving = true
        }

        eventPair.continuation.yield(.roleSelectionUpdated(.stt))
        await store.receive(.refresh(.stt))
        eventPair.continuation.finish()
    }

    func testRefreshWithoutSelectionIsInvalid() async {
        let entry = CapabilityStore.State.Entry()
        let storage = StorageClient.testNoop
        let store = TestStore(initialState: SetupValidityFeature.State()) {
            SetupValidityFeature()
        } withDependencies: {
            $0.capabilityStoreDependency = .mock(entries: [.llm: entry])
            $0.capabilityEvents = .test()
            $0.storageClient = storage
        }

        await store.send(.refresh(.llm))
        await store.receive(._entryLoaded(.llm, entry))
        await store.receive(._validate(.llm, entry))
        await store.receive(._validationCompleted(.llm, .invalid(.selectionMissing))) {
            $0.statuses[.llm] = CapabilityValidity(
                capability: .llm,
                status: .invalid(.selectionMissing)
            )
        }
    }

    func testLLMRequiresConnectedSession() async throws {
        let instanceId = UUID()
        let selection = RoleSelectionRecord(
            capability: .llm,
            instanceId: instanceId,
            resourceID: "llama3",
            paramsJSON: Data(),
            updatedAt: .init()
        )
        let provider = ProviderSnapshot(
            id: instanceId,
            capability: .llm,
            kind: .ollama,
            label: "Ollama",
            baseURL: "http://localhost:11434"
        )
        let entry = CapabilityStore.State.Entry(
            selection: selection,
            provider: provider,
            providers: [provider]
        )
        let storage = StorageClient.testNoop
        let store = TestStore(initialState: SetupValidityFeature.State()) {
            SetupValidityFeature()
        } withDependencies: {
            $0.capabilityStoreDependency = .mock(entries: [.llm: entry])
            $0.capabilityEvents = .test()
            $0.storageClient = storage
        }

        let sessionState = SessionState(
            capability: .llm,
            connectionId: UUID(),
            provider: provider,
            phase: .connecting,
            lastTransitionAt: .init(),
            failure: nil
        )

        await store.send(.sessionStateChanged(.llm, sessionState)) {
            $0.sessionStates[.llm] = sessionState
        }
        await store.receive(._entryLoaded(.llm, entry))
        await store.receive(._validate(.llm, entry))
        await store.receive(._validationCompleted(.llm, .invalid(.sessionNotConnected(.connecting)))) {
            $0.statuses[.llm] = CapabilityValidity(
                capability: .llm,
                status: .invalid(.sessionNotConnected(.connecting))
            )
        }
    }

    func testServerBackedLLMDoesNotRequireResource() async {
        let instanceId = UUID()
        let selection = RoleSelectionRecord(
            capability: .llm,
            instanceId: instanceId,
            resourceID: "",
            paramsJSON: Data(),
            updatedAt: .init()
        )
        let provider = ProviderSnapshot(
            id: instanceId,
            capability: .llm,
            kind: .serverBacked,
            label: "Server",
            baseURL: "http://localhost"
        )
        let entry = CapabilityStore.State.Entry(
            selection: selection,
            provider: provider,
            providers: [provider]
        )
        let storage = StorageClient.testNoop
        let store = TestStore(initialState: SetupValidityFeature.State()) {
            SetupValidityFeature()
        } withDependencies: {
            $0.capabilityStoreDependency = .mock(entries: [.llm: entry])
            $0.storageClient = storage
            $0.capabilityEvents = .test()
        }

        let sessionState = SessionState(
            capability: .llm,
            connectionId: UUID(),
            provider: provider,
            phase: .connected,
            lastTransitionAt: .init(),
            failure: nil
        )

        await store.send(.sessionStateChanged(.llm, sessionState)) {
            $0.sessionStates[.llm] = sessionState
        }
        await store.receive(._entryLoaded(.llm, entry))
        await store.receive(._validate(.llm, entry))
        await store.receive(._validationCompleted(.llm, .valid)) {
            $0.statuses[.llm] = CapabilityValidity(
                capability: .llm,
                status: .valid
            )
        }
    }

    func testTTSRequiresVoiceSelection() async {
        let instanceId = UUID()
        let selection = RoleSelectionRecord(
            capability: .tts,
            instanceId: instanceId,
            resourceID: "en",
            paramsJSON: Data(),
            updatedAt: .init()
        )
        let provider = ProviderSnapshot(
            id: instanceId,
            capability: .tts,
            kind: .apple,
            label: "Apple",
            baseURL: ""
        )
        let entry = CapabilityStore.State.Entry(
            selection: selection,
            provider: provider,
            providers: [provider]
        )
        let storage = StorageClient.testNoop
        let store = TestStore(initialState: SetupValidityFeature.State()) {
            SetupValidityFeature()
        } withDependencies: {
            $0.capabilityStoreDependency = .mock(entries: [.tts: entry])
            $0.capabilityEvents = .test()
            $0.storageClient = storage
        }

        let sessionState = SessionState(
            capability: .tts,
            connectionId: UUID(),
            provider: provider,
            phase: .connected,
            lastTransitionAt: .init(),
            failure: nil
        )

        await store.send(.sessionStateChanged(.tts, sessionState)) {
            $0.sessionStates[.tts] = sessionState
        }
        await store.receive(._entryLoaded(.tts, entry))
        await store.receive(._validate(.tts, entry))
        await store.receive(._validationCompleted(.tts, .invalid(.resourceMissing(.voice)))) {
            $0.statuses[.tts] = CapabilityValidity(
                capability: .tts,
                status: .invalid(.resourceMissing(.voice))
            )
        }
    }

    func testTTSValidWhenVoiceConfigured() async {
        let instanceId = UUID()
        let params = TTSParams(voiceID: "karen")
        let selection = RoleSelectionRecord(
            capability: .tts,
            instanceId: instanceId,
            resourceID: "en",
            paramsJSON: params.toData() ?? Data(),
            updatedAt: .init()
        )
        let provider = ProviderSnapshot(
            id: instanceId,
            capability: .tts,
            kind: .apple,
            label: "Apple",
            baseURL: ""
        )
        let entry = CapabilityStore.State.Entry(
            selection: selection,
            provider: provider,
            providers: [provider]
        )
        let storage = StorageClient.testNoop
        let store = TestStore(initialState: SetupValidityFeature.State()) {
            SetupValidityFeature()
        } withDependencies: {
            $0.capabilityStoreDependency = .mock(entries: [.tts: entry])
            $0.capabilityEvents = .test()
            $0.storageClient = storage
        }

        let sessionState = SessionState(
            capability: .tts,
            connectionId: UUID(),
            provider: provider,
            phase: .connected,
            lastTransitionAt: .init(),
            failure: nil
        )

        await store.send(.sessionStateChanged(.tts, sessionState)) {
            $0.sessionStates[.tts] = sessionState
        }
        await store.receive(._entryLoaded(.tts, entry))
        await store.receive(._validate(.tts, entry))
        await store.receive(._validationCompleted(.tts, .valid)) {
            $0.statuses[.tts] = CapabilityValidity(
                capability: .tts,
                status: .valid
            )
        }
    }

    func testSTTInvalidWhenInstallableMissing() async {
        let instanceId = UUID()
        let selection = RoleSelectionRecord(
            capability: .stt,
            instanceId: instanceId,
            resourceID: "small",
            paramsJSON: Data(),
            updatedAt: .init()
        )
        let provider = ProviderSnapshot(
            id: instanceId,
            capability: .stt,
            kind: .whisper,
            label: "Whisper",
            baseURL: ""
        )
        let entry = CapabilityStore.State.Entry(
            selection: selection,
            provider: provider,
            providers: [provider]
        )
        var storage = StorageClient.testNoop
        storage.installables.localURL = { _, _, _ in nil }

        let store = TestStore(initialState: SetupValidityFeature.State()) {
            SetupValidityFeature()
        } withDependencies: {
            $0.capabilityStoreDependency = .mock(entries: [.stt: entry])
            $0.storageClient = storage
            $0.capabilityEvents = .test()
        }

        let sessionState = SessionState(
            capability: .stt,
            connectionId: UUID(),
            provider: provider,
            phase: .connected,
            lastTransitionAt: .init(),
            failure: nil
        )

        await store.send(.sessionStateChanged(.stt, sessionState)) {
            $0.sessionStates[.stt] = sessionState
        }
        await store.receive(._entryLoaded(.stt, entry))
        await store.receive(._validate(.stt, entry))
        await store.receive(._validationCompleted(.stt, .invalid(.resourceMissing(.sttModel)))) {
            $0.statuses[.stt] = CapabilityValidity(
                capability: .stt,
                status: .invalid(.resourceMissing(.sttModel))
            )
        }
    }

    func testSTTValidWhenInstallablePresent() async throws {
        let instanceId = UUID()
        let selection = RoleSelectionRecord(
            capability: .stt,
            instanceId: instanceId,
            resourceID: "small",
            paramsJSON: Data(),
            updatedAt: .init()
        )
        let provider = ProviderSnapshot(
            id: instanceId,
            capability: .stt,
            kind: .whisper,
            label: "Whisper",
            baseURL: ""
        )
        let entry = CapabilityStore.State.Entry(
            selection: selection,
            provider: provider,
            providers: [provider]
        )

        let tmpURL = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("whisper-\(UUID().uuidString)")
        try Data(repeating: 1, count: 16).write(to: tmpURL)
        defer { try? FileManager.default.removeItem(at: tmpURL) }

        var storage = StorageClient.testNoop
        storage.installables.localURL = { capability, kind, resourceID in
            XCTAssertEqual(capability, .stt)
            XCTAssertEqual(kind, provider.kind)
            XCTAssertEqual(resourceID, selection.resourceID)
            return tmpURL
        }

        let store = TestStore(initialState: SetupValidityFeature.State()) {
            SetupValidityFeature()
        } withDependencies: {
            $0.capabilityStoreDependency = .mock(entries: [.stt: entry])
            $0.storageClient = storage
            $0.capabilityEvents = .test()
        }

        let sessionState = SessionState(
            capability: .stt,
            connectionId: UUID(),
            provider: provider,
            phase: .connected,
            lastTransitionAt: .init(),
            failure: nil
        )

        await store.send(.sessionStateChanged(.stt, sessionState)) {
            $0.sessionStates[.stt] = sessionState
        }
        await store.receive(._entryLoaded(.stt, entry))
        await store.receive(._validate(.stt, entry))
        await store.receive(._validationCompleted(.stt, .valid)) {
            $0.statuses[.stt] = CapabilityValidity(
                capability: .stt,
                status: .valid
            )
        }
    }

}

@MainActor
private extension CapabilityStoreDependency {
    static func mock(
        entries: [Capability: CapabilityStore.State.Entry]
    ) -> Self {
        let store = Store(initialState: CapabilityStore.State(entries: entries)) {
            Reduce<CapabilityStore.State, CapabilityStore.Action> { state, action in
                switch action {
                case let ._selectionChanged(capability, record):
                    state.setSelection(record, for: capability)
                case let ._providersChanged(capability, providers):
                    state.setProviders(providers, for: capability)
                case let ._installablesChanged(capability, installables):
                    state.setInstallables(installables, for: capability)
                case .task:
                    return .none
                }
                return .none
            }
        }
        return CapabilityStoreDependency(
            resolve: { @MainActor in store }
        )
    }
}

private extension CapabilityEvents {
    static func test(
        subscribe: @escaping @Sendable () -> AsyncStream<CapabilityEvent> = {
            AsyncStream { continuation in
                continuation.finish()
            }
        },
        emit: @escaping @Sendable (CapabilityEvent) -> Void = { _ in }
    ) -> CapabilityEvents {
        CapabilityEvents(
            subscribe: subscribe,
            emit: emit
        )
    }
}

@MainActor
private extension SessionStateStoreDependency {
    static func mock(state: SessionStateFeature.State = .init()) -> Self {
        let store = Store(initialState: state) {
            Reduce<SessionStateFeature.State, SessionStateFeature.Action> { _, _ in
                .none
            }
        }
        return .live(store: store)
    }
}
