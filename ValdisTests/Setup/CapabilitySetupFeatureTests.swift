@testable import Valdis
import ComposableArchitecture
import XCTest

final class CapabilitySetupFeatureTests: XCTestCase {
    @MainActor
    func testTaskLoadsProviderSnapshotsAndHydrates() async throws {
        let snapshots = [
            ProviderSnapshot(
                id: UUID(),
                capability: .llm,
                kind: .ollama,
                label: "Ollama",
                baseURL: "http://localhost"
            )
        ]

        let initialProviderID = UUID()
        let store = TestStore(
            initialState: CapabilitySetupFeature.State(
                capability: .llm,
                providerKind: .apple,
                mode: .apple(
                    AppleProviderSetupFeature.State(
                        instanceId: initialProviderID,
                        isValid: true
                    )
                ),
                selectedProviderId: initialProviderID,
                currentProviderId: initialProviderID,
                lastHydration: .apple(initialProviderID)
            )
        ) {
            CapabilitySetupFeature()
        }

        store.dependencies.uuid = IdGenerator { UUID() }
        store.dependencies.storageClient = StorageClient(
            selections: StorageSelectionClient(apply: { _ in }),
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

        let payload = CapabilitySetupFeature.TaskPayload(
            capability: .llm,
            currentProviderId: nil,
            hydration: .none
        )

        await store.send(.task(payload)) { state in
            state.currentProviderId = payload.currentProviderId
            state.selectedProviderId = payload.currentProviderId
            state.lastHydration = payload.hydration
        }

        await store.receive(.hydrate(.none)) { state in
            state.providerKind = nil
            state.mode = .idle
        }

        await store.receive(.providerSnapshotsResponse(snapshots)) { state in
            state.providerSnapshots = snapshots
        }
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
                pendingProviderId: nil,
                currentProviderId: nil
            )
        ) {
            CapabilitySetupFeature()
        }

        store.dependencies.uuid = IdGenerator { UUID() }
        store.dependencies.storageClient = storage.client()

        await store.send(.selectProvider(providerID)) { state in
            state.pendingProviderId = providerID
            state.selectedProviderId = providerID
        }
        await store.finish()

        let applyCalls = await storage.selectionWrites()
        XCTAssertEqual(applyCalls.count, 1)
        XCTAssertEqual(applyCalls.first?.instanceId, providerID)
        XCTAssertEqual(applyCalls.first?.capability, .llm)
    }

    @MainActor
    func testSelectServerBackedProviderWhileLocalServerEnabledSkipsStorageWrite() async throws {
        let providerID = UUID()
        let snapshot = ProviderSnapshot(
            id: providerID,
            capability: .llm,
            kind: .serverBacked,
            label: "Server",
            baseURL: "https://example.com"
        )

        let storage = StorageDependencySpy(providerSnapshots: [snapshot])

        let store = TestStore(
            initialState: CapabilitySetupFeature.State(
                capability: .llm,
                providerSnapshots: [snapshot],
                selectedProviderId: nil,
                pendingProviderId: nil,
                currentProviderId: nil,
                isLocalRealtimeServerEnabled: true
            )
        ) {
            CapabilitySetupFeature()
        }

        store.dependencies.uuid = IdGenerator { UUID() }
        store.dependencies.storageClient = storage.client()

        await store.send(.selectProvider(providerID)) { state in
            state.pendingProviderId = providerID
            state.selectedProviderId = providerID
        }
        await store.finish()

        let writes = await storage.selectionWrites()
        XCTAssertTrue(writes.isEmpty)
    }

    @MainActor
    func testServerBackedProviderInvalidWhenLocalServerEnabled() async throws {
        let serverBackedState = ServerBackedSetupFeature.State(
            status: .success,
            isValid: true
        )

        let store = TestStore(
            initialState: CapabilitySetupFeature.State(
                capability: .llm,
                providerKind: .serverBacked,
                mode: .serverBacked(serverBackedState)
            )
        ) {
            CapabilitySetupFeature()
        }

        XCTAssertTrue(store.state.isProviderValid)
        XCTAssertNil(store.state.providerValidationError)

        await store.send(.syncLocalServer(true)) { state in
            state.isLocalRealtimeServerEnabled = true
        }

        XCTAssertFalse(store.state.isProviderValid)
        XCTAssertEqual(
            store.state.providerValidationError,
            CapabilitySetupFeature.State.serverBackedConflictMessage
        )

        await store.send(.syncLocalServer(false)) { state in
            state.isLocalRealtimeServerEnabled = false
        }

        XCTAssertTrue(store.state.isProviderValid)
        XCTAssertNil(store.state.providerValidationError)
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
                }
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
