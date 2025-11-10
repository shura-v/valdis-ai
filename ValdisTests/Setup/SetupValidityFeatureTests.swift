import ComposableArchitecture
import Foundation
import XCTest

@testable import Valdis

@MainActor
final class SetupValidityFeatureTests: XCTestCase {
    func testRefreshWithoutSelectionIsInvalid() async {
        let entry = CapabilityStore.State.Entry()
        let store = TestStore(initialState: SetupValidityFeature.State()) {
            SetupValidityFeature()
        } withDependencies: {
            $0.capabilityStoreDependency = .mock(entries: [.llm: entry])
        }

        await store.send(.refresh(.llm))
        await store.receive(._entryLoaded(.llm, entry)) {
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
        let store = TestStore(initialState: SetupValidityFeature.State()) {
            SetupValidityFeature()
        } withDependencies: {
            $0.capabilityStoreDependency = .mock(entries: [.llm: entry])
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
        await store.receive(._entryLoaded(.llm, entry)) {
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
        let store = TestStore(initialState: SetupValidityFeature.State()) {
            SetupValidityFeature()
        } withDependencies: {
            $0.capabilityStoreDependency = .mock(entries: [.llm: entry])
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
        await store.receive(._entryLoaded(.llm, entry)) {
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
        let store = TestStore(initialState: SetupValidityFeature.State()) {
            SetupValidityFeature()
        } withDependencies: {
            $0.capabilityStoreDependency = .mock(entries: [.tts: entry])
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
        await store.receive(._entryLoaded(.tts, entry)) {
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
        let store = TestStore(initialState: SetupValidityFeature.State()) {
            SetupValidityFeature()
        } withDependencies: {
            $0.capabilityStoreDependency = .mock(entries: [.tts: entry])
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
        await store.receive(._entryLoaded(.tts, entry)) {
            $0.statuses[.tts] = CapabilityValidity(
                capability: .tts,
                status: .valid
            )
        }
    }
}

@MainActor
private extension CapabilityStoreDependency {
    static func mock(entries: [Capability: CapabilityStore.State.Entry]) -> Self {
        let store = Store(initialState: CapabilityStore.State(entries: entries)) {
            Reduce<CapabilityStore.State, CapabilityStore.Action> { _, _ in .none }
        }
        return .live(store: store)
    }
}
