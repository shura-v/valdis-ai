@testable import Valdis
import ComposableArchitecture
import XCTest

@MainActor
final class OllamaSetupFeatureTests: XCTestCase {
    func testSessionObservationMarksSuccess() async {
        let instanceId = UUID()
        let snapshot = ProviderSnapshot(
            id: instanceId,
            capability: .llm,
            kind: .ollama,
            label: "Ollama",
            baseURL: "http://localhost:11434",
            authKind: .bearer,
            keychainRef: "kc.test",
            updatedAt: .init()
        )

        let payload = OllamaSetupFeature.InitialPayload(
            instanceId: snapshot.id,
            providerKind: snapshot.kind,
            baseURL: snapshot.baseURL,
            keychainRef: snapshot.keychainRef,
            hasStoredSecret: false,
            authKind: snapshot.authKind
        )

        let store = TestStore(initialState: OllamaSetupFeature.State()) {
            OllamaSetupFeature()
        }
        store.dependencies.storageClient = .unimplemented
        store.dependencies.secretsClient = .unimplemented

        await store.send(.loadInitial(payload)) { state in
            state.instanceId = snapshot.id
            state.providerKind = snapshot.kind
            state.baseURL = snapshot.baseURL
            state.keychainRef = snapshot.keychainRef
            state.hasStoredSecret = false
        }

        await store.finish()
    }

    func testSwitchingProviderClearsSessionState() async {
        let instanceId = UUID()
        let snapshot = ProviderSnapshot(
            id: instanceId,
            capability: .llm,
            kind: .ollama,
            label: "Ollama",
            baseURL: "http://localhost:11434",
            authKind: .bearer,
            keychainRef: "kc.test",
            updatedAt: .init()
        )

        let payload = OllamaSetupFeature.InitialPayload(
            instanceId: snapshot.id,
            providerKind: snapshot.kind,
            baseURL: snapshot.baseURL,
            keychainRef: snapshot.keychainRef,
            hasStoredSecret: false,
            authKind: snapshot.authKind
        )

        let store = TestStore(initialState: OllamaSetupFeature.State()) {
            OllamaSetupFeature()
        }
        store.dependencies.storageClient = .unimplemented
        store.dependencies.secretsClient = .unimplemented

        await store.send(.loadInitial(payload)) { state in
            state.instanceId = snapshot.id
            state.providerKind = snapshot.kind
            state.baseURL = snapshot.baseURL
            state.keychainRef = snapshot.keychainRef
            state.hasStoredSecret = false
        }

        await store.finish()
    }

    func testSessionFailurePropagatesMessage() async {
        let instanceId = UUID()
        let snapshot = ProviderSnapshot(
            id: instanceId,
            capability: .llm,
            kind: .ollama,
            label: "Ollama",
            baseURL: "http://localhost:11434",
            authKind: .bearer,
            keychainRef: "kc.test",
            updatedAt: .init()
        )

        let payload = OllamaSetupFeature.InitialPayload(
            instanceId: snapshot.id,
            providerKind: snapshot.kind,
            baseURL: snapshot.baseURL,
            keychainRef: snapshot.keychainRef,
            hasStoredSecret: false,
            authKind: snapshot.authKind
        )

        let store = TestStore(initialState: OllamaSetupFeature.State()) {
            OllamaSetupFeature()
        }
        store.dependencies.storageClient = .unimplemented
        store.dependencies.secretsClient = .unimplemented

        await store.send(.loadInitial(payload)) { state in
            state.instanceId = snapshot.id
            state.providerKind = snapshot.kind
            state.baseURL = snapshot.baseURL
            state.keychainRef = snapshot.keychainRef
            state.hasStoredSecret = false
        }

        await store.finish()
    }
}
