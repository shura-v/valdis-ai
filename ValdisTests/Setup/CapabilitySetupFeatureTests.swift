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
        let provider = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .ollama,
            label: "Ollama",
            baseURL: "http://localhost",
            authKind: .none
        )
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
        let sessionState = SessionState(
            capability: .llm,
            connectionId: UUID(),
            provider: provider,
            phase: .connected,
            lastTransitionAt: Date(),
            failure: nil
        )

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
        var setupSessions = SetupSessionsClient.unimplemented
        setupSessions.observeStream = { capability, replay in
            XCTAssertEqual(capability, .llm)
            XCTAssertTrue(replay)
            return AsyncStream { continuation in
                continuation.yield(sessionState)
                continuation.finish()
            }
        }
        store.dependencies.setupSessions = setupSessions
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

        await store.receive(.sessionStateUpdated(sessionState)) { state in
            state.currentProviderId = provider.id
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
            childState.status = .idle
            childState.isValid = false
            childState.sessionPhase = .idle
            childState.sessionFailureMessage = nil
            state.mode = .ollama(childState)
        }

        await store.receive(.providerSnapshotsResponse(snapshots)) { state in
            state.providerSnapshots = snapshots
        }

        await store.receive(.mode(.ollama(.sessionStateChanged(sessionState)))) { state in
            guard case var .ollama(childState) = state.mode else {
                return XCTFail("Expected ollama child state")
            }
            childState.sessionPhase = sessionState.phase
            childState.sessionFailureMessage = sessionState.failure?.message
            childState.isChecking = false
            childState.status = .success
            childState.isValid = true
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
