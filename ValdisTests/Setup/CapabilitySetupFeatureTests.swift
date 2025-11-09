@testable import Valdis
import ComposableArchitecture
import XCTest

final class CapabilitySetupFeatureTests: XCTestCase {
    @MainActor
    func testTaskLoadsProviderSnapshotsAndHydrates() async throws {
        let provider = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .ollama,
            label: "Ollama",
            baseURL: "http://localhost",
            authKind: .none
        )
        let snapshots = [provider]
        let hydrationPayload = CapabilitySetupFeature.ProviderHydration.ollama(
            .init(
                instanceId: provider.id,
                providerKind: provider.kind,
                baseURL: provider.baseURL,
                keychainRef: provider.keychainRef,
                hasStoredSecret: false,
                authKind: provider.authKind
            )
        )

        let store = TestStore(
            initialState: CapabilitySetupFeature.State(
                capability: .llm
            )
        ) {
            CapabilitySetupFeature()
        }

        store.dependencies.uuid = IdGenerator { UUID() }

        let selectionRecord = RoleSelectionRecord(
            capability: .llm,
            instanceId: provider.id,
            resourceID: "",
            paramsJSON: Data(),
            updatedAt: Date()
        )
        var setupSelection = SetupSelectionClient.unimplemented
        setupSelection.observeStream = { capability, replay in
            XCTAssertEqual(capability, .llm)
            XCTAssertTrue(replay)
            return AsyncStream { continuation in
                continuation.yield(selectionRecord)
                continuation.finish()
            }
        }
        store.dependencies.setupSelection = setupSelection
        store.dependencies.storageClient = StorageClient(
            selections: StorageSelectionClient(
                apply: { _ in },
                snapshot: { _ in nil },
                observe: { _, _ in AsyncStream { $0.finish() } }
            ),
            providerInstances: StorageProviderInstancesClient(
                list: { capability in
                    XCTAssertEqual(capability, .llm)
                    return snapshots
                },
                edit: { _ in nil },
                snapshot: { _ in nil },
                kind: { _ in nil }
            ),
            installables: .unimplemented,
            conversations: .unimplemented,
            tempHistory: .unimplemented
        )

        await store.send(.task)

        await store.receive(.providerSnapshotsResponse(snapshots)) { state in
            state.providerSnapshots = snapshots
            state.selectedProviderId = nil
            state.lastHydration = .some(.none)
        }

        await store.receive(.hydrate(.none))

        await store.receive(.selectionRecordUpdated(selectionRecord)) { state in
            state.selectionRecord = selectionRecord
            state.pendingProviderId = nil
            state.selectedProviderId = provider.id
            state.lastHydration = hydrationPayload
        }

        await store.receive(.hydrate(hydrationPayload)) { state in
            state.providerKind = .ollama
            state.mode = .ollama(OllamaSetupFeature.State())
        }

        guard case let .ollama(initialPayload) = hydrationPayload else {
            return XCTFail("Expected ollama hydration payload")
        }

        await store.receive(.mode(.ollama(.loadInitial(initialPayload)))) { state in
            guard case var .ollama(childState) = state.mode else {
                return XCTFail("Expected ollama child state")
            }
            childState.instanceId = initialPayload.instanceId
            childState.providerKind = initialPayload.providerKind
            childState.baseURL = initialPayload.baseURL.nonEmpty ?? OllamaSetupFeature.State.defaultBaseURL
            childState.keychainRef = initialPayload.keychainRef
            childState.hasStoredSecret = initialPayload.hasStoredSecret
            state.mode = .ollama(childState)
        }

        await store.finish()
    }

    @MainActor
    func testSelectProviderUpdatesSelectionAndInvokesStorage() async throws {
        let providerID = UUID()
        let snapshot = ProviderSnapshot(
            id: providerID,
            capability: .llm,
            kind: .ollama,
            label: "Ollama",
            baseURL: "http://localhost"
        )

        let storage = StorageDependencySpy(providerSnapshots: [snapshot])

        let store = TestStore(
            initialState: CapabilitySetupFeature.State(
                capability: .llm,
                providerSnapshots: [snapshot],
                selectedProviderId: nil,
                pendingProviderId: nil
            )
        ) {
            CapabilitySetupFeature()
        }

        store.dependencies.uuid = IdGenerator { UUID() }
        store.dependencies.storageClient = storage.client()

        let hydrationPayload = CapabilitySetupFeature.ProviderHydration.ollama(
            .init(
                instanceId: providerID,
                providerKind: snapshot.kind,
                baseURL: snapshot.baseURL,
                keychainRef: snapshot.keychainRef,
                hasStoredSecret: false,
                authKind: snapshot.authKind
            )
        )

        await store.send(.selectProvider(providerID)) { state in
            state.pendingProviderId = providerID
            state.selectedProviderId = providerID
            state.lastHydration = hydrationPayload
        }
        await store.receive(.hydrate(hydrationPayload)) { state in
            state.providerKind = .ollama
            state.mode = .ollama(OllamaSetupFeature.State())
        }
        guard case let .ollama(initialPayload) = hydrationPayload else {
            return XCTFail("Expected ollama payload")
        }
        await store.receive(.mode(.ollama(.loadInitial(initialPayload)))) { state in
            guard case var .ollama(childState) = state.mode else {
                return XCTFail("Expected ollama child state")
            }
            childState.instanceId = initialPayload.instanceId
            childState.providerKind = initialPayload.providerKind
            childState.baseURL = initialPayload.baseURL.nonEmpty ?? OllamaSetupFeature.State.defaultBaseURL
            childState.keychainRef = initialPayload.keychainRef
            childState.hasStoredSecret = initialPayload.hasStoredSecret
            state.mode = .ollama(childState)
        }

        await store.send(.selectProvider(providerID))

        await store.finish()

        let applyCalls = await storage.selectionWrites()
        XCTAssertEqual(applyCalls.count, 2)
        XCTAssertEqual(applyCalls.first?.instanceId, providerID)
        XCTAssertEqual(applyCalls.first?.capability, .llm)
        XCTAssertEqual(applyCalls.last?.instanceId, providerID)
        XCTAssertEqual(applyCalls.last?.capability, .llm)
    }

    @MainActor
    func testSelectProviderIgnoresMissingSnapshot() async throws {
        let providerID = UUID()
        let storage = StorageDependencySpy(providerSnapshots: [])

        let store = TestStore(
            initialState: CapabilitySetupFeature.State(
                capability: .llm,
                providerSnapshots: [],
                selectedProviderId: nil,
                pendingProviderId: nil
            )
        ) {
            CapabilitySetupFeature()
        }

        store.dependencies.storageClient = storage.client()

        await store.send(.selectProvider(providerID))
        await store.finish()

        let writes = await storage.selectionWrites()
        XCTAssertTrue(writes.isEmpty)
        XCTAssertNil(store.state.pendingProviderId)
        XCTAssertNil(store.state.selectedProviderId)
    }

    func testIsProviderConfiguredRequiresSelectionAndConnectedSession() {
        let instanceId = UUID()
        var state = CapabilitySetupFeature.State(
            capability: .llm,
            providerKind: .ollama,
            selectionRecord: RoleSelectionRecord(
                capability: .llm,
                instanceId: instanceId,
                resourceID: "",
                paramsJSON: Data(),
                updatedAt: .now
            )
        )

        var child = OllamaSetupFeature.State()
        child.instanceId = instanceId
        child.providerKind = .ollama
        child.baseURL = "http://localhost:11434"
        state.mode = .ollama(child)

        let snapshot = ProviderSnapshot(
            id: instanceId,
            capability: .llm,
            kind: .ollama,
            label: "Ollama",
            baseURL: "http://localhost:11434",
            authKind: .bearer
        )

        var sessionState = SessionState(
            capability: .llm,
            connectionId: UUID(),
            provider: snapshot,
            phase: .connected,
            lastTransitionAt: .now,
            failure: nil
        )

        XCTAssertTrue(state.isProviderConfigured(sessionState: sessionState))

        sessionState.phase = .connecting
        XCTAssertFalse(state.isProviderConfigured(sessionState: sessionState))
    }

    func testIsProviderConfiguredFallsBackForSTT() {
        var state = CapabilitySetupFeature.State(
            capability: .stt
        )
        var child = WhisperProviderSetupFeature.State()
        child.isValid = true
        state.mode = .whisper(child)

        XCTAssertTrue(state.isProviderConfigured(sessionState: nil))

        child.isValid = false
        state.mode = .whisper(child)

        XCTAssertFalse(state.isProviderConfigured(sessionState: nil))
    }

}

private final class StorageDependencySpy: @unchecked Sendable {
    private actor State {
        var writes: [StorageSelectionWrite] = []

        func record(_ write: StorageSelectionWrite) {
            writes.append(write)
        }

        func snapshot() -> [StorageSelectionWrite] {
            writes
        }
    }

    private let state = State()
    private let snapshots: [ProviderSnapshot]

    init(providerSnapshots: [ProviderSnapshot]) {
        self.snapshots = providerSnapshots
    }

    func client() -> StorageClient {
        StorageClient(
            selections: StorageSelectionClient(
                apply: { write in
                    await self.state.record(write)
                },
                snapshot: { _ in nil },
                observe: { _, _ in AsyncStream { $0.finish() } }
            ),
            providerInstances: StorageProviderInstancesClient(
                list: { _ in self.snapshots },
                edit: { _ in nil },
                snapshot: { _ in nil },
                kind: { _ in nil }
            ),
            installables: .unimplemented,
            conversations: .unimplemented,
            tempHistory: .unimplemented
        )
    }

    func selectionWrites() async -> [StorageSelectionWrite] {
        await state.snapshot()
    }
}
