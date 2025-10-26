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
                baseURL: "http://localhost",
                connectionType: .http,
                endpointScope: .inApp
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

        store.dependencies.uuid = UUIDGenerator(generate: { UUID() })
        store.dependencies.workflowStorage = WorkflowStorageClient(
            selections: WorkflowSelectionClient(apply: { _ in }),
            providerInstances: WorkflowProviderInstancesClient(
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
            baseURL: "http://localhost",
            connectionType: .http,
            endpointScope: .inApp
        )

        let storage = WorkflowStorageSpy(providerSnapshots: [snapshot])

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

        store.dependencies.uuid = UUIDGenerator(generate: { UUID() })
        store.dependencies.workflowStorage = storage.client()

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
}

private final class WorkflowStorageSpy: @unchecked Sendable {
    private actor State {
        var writes: [WorkflowSelectionWrite] = []

        func record(_ write: WorkflowSelectionWrite) {
            writes.append(write)
        }

        func snapshot() -> [WorkflowSelectionWrite] {
            writes
        }
    }

    private let state = State()
    private let snapshots: [ProviderSnapshot]

    init(providerSnapshots: [ProviderSnapshot]) {
        self.snapshots = providerSnapshots
    }

    func client() -> WorkflowStorageClient {
        WorkflowStorageClient(
            selections: WorkflowSelectionClient(
                apply: { write in
                    await self.state.record(write)
                }
            ),
            providerInstances: WorkflowProviderInstancesClient(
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

    func selectionWrites() async -> [WorkflowSelectionWrite] {
        await state.snapshot()
    }
}
