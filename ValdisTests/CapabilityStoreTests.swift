@testable import Valdis
import ComposableArchitecture
import XCTest

@MainActor
final class CapabilityStoreTests: XCTestCase {
    func testSelectionAndProviderObservations() async throws {
        let storage = try Storage.makeInMemoryTestStorage()
        let store = TestStore(initialState: CapabilityStore.State()) {
            CapabilityStore(
                roleSelectionRepo: storage.roleSelection,
                providerInstanceRepo: storage.providerInstances,
                installableResourceRepo: storage.installables
            )
        }

        store.exhaustivity = .off

        await store.send(.task) { state in
            state.isObserving = true
        }

        let provider = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .http,
            label: "Test server",
            baseURL: "http://localhost/v1",
            apiType: .completions
        )

        await store.send(._providersChanged(.llm, [provider])) { state in
            state.entries[.llm]?.providers = [provider]
        }

        let record = RoleSelectionRecord(
            capability: .llm,
            instanceId: provider.id,
            resourceID: "default-model",
            paramsJSON: Data(),
            updatedAt: .now
        )

        await store.send(._selectionChanged(.llm, record)) { state in
            state.entries[.llm]?.selection = record
            state.entries[.llm]?.provider = provider
        }
    }

    func testProviderUpdatesStreamIntoState() async throws {
        let storage = try Storage.makeInMemoryTestStorage()
        let store = TestStore(initialState: CapabilityStore.State()) {
            CapabilityStore(
                roleSelectionRepo: storage.roleSelection,
                providerInstanceRepo: storage.providerInstances,
                installableResourceRepo: storage.installables
            )
        }

        store.exhaustivity = .off

        await store.send(.task) { state in
            state.isObserving = true
        }

        let initialProvider = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .http,
            label: "Initial",
            baseURL: "http://localhost/v1",
            apiType: .completions
        )

        await store.send(._providersChanged(.llm, [initialProvider])) { state in
            state.entries[.llm]?.providers = [initialProvider]
        }

        let record = RoleSelectionRecord(
            capability: .llm,
            instanceId: initialProvider.id,
            resourceID: "model",
            paramsJSON: Data(),
            updatedAt: .now
        )

        await store.send(._selectionChanged(.llm, record)) { state in
            state.entries[.llm]?.selection = record
            state.entries[.llm]?.provider = initialProvider
        }

        let updatedProvider = ProviderSnapshot(
            id: initialProvider.id,
            capability: .llm,
            kind: .http,
            label: "Updated",
            baseURL: "http://localhost/v1",
            apiType: .responses
        )

        await store.send(._providersChanged(.llm, [updatedProvider])) { state in
            state.entries[.llm]?.providers = [updatedProvider]
            state.entries[.llm]?.provider = updatedProvider
        }
    }

    func testInstallablesUpdateEntry() async throws {
        let storage = try Storage.makeInMemoryTestStorage()
        let store = TestStore(initialState: CapabilityStore.State()) {
            CapabilityStore(
                roleSelectionRepo: storage.roleSelection,
                providerInstanceRepo: storage.providerInstances,
                installableResourceRepo: storage.installables
            )
        }

        store.exhaustivity = .off

        await store.send(.task) { state in
            state.isObserving = true
        }

        let snapshots = [
            InstallableResourceSnapshot(
                id: UUID(),
                capability: .stt,
                providerKind: .whisper,
                resourceID: "small",
                localPath: "/tmp/whisper-small.bin",
                sizeBytes: 512,
                isComplete: true,
                updatedAt: .now
            ),
            InstallableResourceSnapshot(
                id: UUID(),
                capability: .stt,
                providerKind: .whisper,
                resourceID: "medium",
                localPath: "/tmp/whisper-medium.bin",
                sizeBytes: 1024,
                isComplete: true,
                updatedAt: .now
            )
        ]

        await store.send(._installablesChanged(.stt, snapshots)) { state in
            state.entries[.stt]?.installables = snapshots.sorted {
                $0.resourceID < $1.resourceID
            }
        }
    }
}
