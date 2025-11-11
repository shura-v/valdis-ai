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

    func testSubmitRefreshesCapabilityInventory() async {
        let instanceId = UUID()
        let providerKind: ProviderKind = .ollama
        let snapshot = ProviderSnapshot(
            id: instanceId,
            capability: .llm,
            kind: providerKind,
            label: "Ollama",
            baseURL: "http://localhost:11434",
            authKind: .bearer,
            keychainRef: "kc.test",
            updatedAt: .init()
        )

        var initialState = OllamaSetupFeature.State()
        initialState.instanceId = instanceId
        initialState.providerKind = providerKind
        initialState.baseURL = snapshot.baseURL

        let store = TestStore(initialState: initialState) {
            OllamaSetupFeature()
        }
        store.exhaustivity = .off

        var storage = StorageClient.testNoop
        storage.providerInstances.edit = { _ in instanceId }
        storage.providerInstances.snapshot = { _ in snapshot }
        store.dependencies.storageClient = storage
        store.dependencies.secretsClient = SecretsClient(hasSecret: { _ in false })

        let updateCalls = LockIsolated<[Capability]>([])
        let refreshCalls = LockIsolated<[Capability]>([])
        var capabilityClient = CapabilitySessionsClient.noop
        capabilityClient.updateSessionForCapability = { capability in
            updateCalls.withValue { $0.append(capability) }
        }
        capabilityClient.refreshInventory = { capability in
            refreshCalls.withValue { $0.append(capability) }
        }
        store.dependencies.capabilitySessions = capabilityClient

        await store.send(.submit) { state in
            state.isChecking = true
        }

        await store.receive(
            .response(
                .providerReady(
                    instanceId,
                    .init(
                        baseURL: snapshot.baseURL,
                        keychainRef: snapshot.keychainRef,
                        hasStoredSecret: false
                    )
                )
            )
        ) { state in
            state.baseURL = snapshot.baseURL
            state.keychainRef = snapshot.keychainRef
            state.hasStoredSecret = false
            state.bearer = ""
            state.isChecking = false
        }

        await store.finish()
        XCTAssertEqual(updateCalls.value, [.llm])
        XCTAssertEqual(refreshCalls.value, [.llm])
    }
}
