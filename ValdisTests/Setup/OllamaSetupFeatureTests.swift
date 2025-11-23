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
        store.dependencies.capabilitySessions = .noop
        store.dependencies.capabilitySessions = .noop
        store.dependencies.capabilitySessions = .noop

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

    func testSubmitRefreshesInventoryWhenValuesUnchanged() async {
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
        let editCalls = LockIsolated(0)
        storage.providerInstances.edit = { edit in
            editCalls.withValue { $0 += 1 }
            return edit.id
        }
        storage.providerInstances.snapshot = { _ in snapshot }
        let selectionApplyCalls = LockIsolated(0)
        storage.selections.apply = { _ in
            selectionApplyCalls.withValue { $0 += 1 }
        }
        storage.selections.snapshot = { capability in
            guard capability == .llm else { return nil }
            return RoleSelectionRecord(
                capability: .llm,
                instanceId: instanceId,
                resourceID: "",
                paramsJSON: Data(),
                updatedAt: Date()
            )
        }
        store.dependencies.storageClient = storage
        store.dependencies.secretsClient = SecretsClient(hasSecret: { _ in false })

        let refreshCalls = LockIsolated<[Capability]>([])
        var capabilityClient = CapabilitySessionsClient.noop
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
        XCTAssertEqual(refreshCalls.value, [.llm])
        XCTAssertEqual(editCalls.value, 0)
        XCTAssertEqual(selectionApplyCalls.value, 0)
    }

    func testSubmitUpdatesStorageWhenValuesChange() async {
        let instanceId = UUID()
        let providerKind: ProviderKind = .ollama
        let initialSnapshot = ProviderSnapshot(
            id: instanceId,
            capability: .llm,
            kind: providerKind,
            label: "Ollama",
            baseURL: "http://old-host",
            authKind: .bearer,
            keychainRef: "kc.test",
            updatedAt: .init()
        )

        var initialState = OllamaSetupFeature.State()
        initialState.instanceId = instanceId
        initialState.providerKind = providerKind
        initialState.baseURL = "http://new-host"

        let store = TestStore(initialState: initialState) {
            OllamaSetupFeature()
        }
        store.exhaustivity = .off

        let currentBaseURL = LockIsolated(initialSnapshot.baseURL)
        var storage = StorageClient.testNoop
        let editCalls = LockIsolated(0)
        storage.providerInstances.edit = { edit in
            editCalls.withValue { $0 += 1 }
            if let baseURL = edit.baseURL {
                currentBaseURL.withValue { $0 = baseURL }
            }
            return edit.id
        }
        storage.providerInstances.snapshot = { _ in
            ProviderSnapshot(
                id: instanceId,
                capability: .llm,
                kind: providerKind,
                label: "Ollama",
                baseURL: currentBaseURL.value,
                authKind: .bearer,
                keychainRef: "kc.test",
                updatedAt: .init()
            )
        }

        let selectionApplyCalls = LockIsolated(0)
        let lastWrite = LockIsolated<StorageSelectionWrite?>(nil)
        storage.selections.snapshot = { capability in
            guard capability == .llm else { return nil }
            return RoleSelectionRecord(
                capability: .llm,
                instanceId: instanceId,
                resourceID: "legacy-model",
                paramsJSON: Data([1, 2, 3]),
                updatedAt: Date()
            )
        }
        storage.selections.apply = { write in
            selectionApplyCalls.withValue { $0 += 1 }
            lastWrite.setValue(write)
        }
        store.dependencies.storageClient = storage
        store.dependencies.secretsClient = SecretsClient(hasSecret: { _ in true })
        let refreshCalls = LockIsolated<[Capability]>([])
        var capabilityClient = CapabilitySessionsClient.noop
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
                        baseURL: "http://new-host",
                        keychainRef: "kc.test",
                        hasStoredSecret: true
                    )
                )
            )
        ) { state in
            state.baseURL = "http://new-host"
            state.keychainRef = "kc.test"
            state.hasStoredSecret = true
            state.bearer = ""
            state.isChecking = false
        }

        await store.finish()
        XCTAssertEqual(editCalls.value, 1)
        XCTAssertEqual(selectionApplyCalls.value, 1)
        XCTAssertEqual(lastWrite.value?.params, .llm(nil))
        XCTAssertEqual(refreshCalls.value, [])
    }

    func testSubmitCreatesSelectionWhenMissing() async {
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
        storage.providerInstances.snapshot = { _ in snapshot }
        let selectionApplyCalls = LockIsolated(0)
        let lastWrite = LockIsolated<StorageSelectionWrite?>(nil)
        storage.selections.snapshot = { _ in nil }
        storage.selections.apply = { write in
            selectionApplyCalls.withValue { $0 += 1 }
            lastWrite.setValue(write)
        }
        store.dependencies.storageClient = storage
        store.dependencies.secretsClient = SecretsClient(hasSecret: { _ in false })
        store.dependencies.capabilitySessions = .noop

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
        XCTAssertEqual(selectionApplyCalls.value, 1)
        let write = lastWrite.value
        XCTAssertEqual(write?.instanceId, instanceId)
        XCTAssertEqual(write?.params, .llm(nil))
    }
}
