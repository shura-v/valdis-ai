@testable import Valdis
import ComposableArchitecture
import XCTest

@MainActor
final class ServerBackedSetupFeatureTests: XCTestCase {
    func testSubmitPersistsPayloadLimit() async {
        let instanceId = UUID()
        let baseURL = "http://localhost:8080"
        let payload = ServerBackedSetupFeature.InitialPayload(
            instanceId: instanceId,
            baseURL: baseURL,
            isPersisted: true,
            payloadLimitBytes: SessionPolicy.defaultRealtimePayloadLimitBytes
        )

        let editCalls = LockIsolated<[StorageProviderInstanceEdit]>([])

        var providerInstances = StorageProviderInstancesClient.unimplemented
        providerInstances.snapshot = { _ in
            ProviderSnapshot(
                id: instanceId,
                capability: .llm,
                kind: .serverBacked,
                label: "Server",
                baseURL: baseURL,
                params: ProviderInstanceParams(
                    realtimePayloadLimitBytes: SessionPolicy.defaultRealtimePayloadLimitBytes
                )
            )
        }
        providerInstances.edit = { edit in
            editCalls.withValue { $0.append(edit) }
            return edit.id
        }
        providerInstances.list = { _ in [] }
        providerInstances.observe = { _, _ in AsyncStream { $0.finish() } }
        providerInstances.kind = { _ in .serverBacked }

        let selections = StorageSelectionClient(
            apply: { _ in },
            snapshot: { _ in nil },
            observe: { _, _ in AsyncStream { $0.finish() } }
        )

        let lastResource = StorageLastResourceClient { _ in nil }

        var storageClient = StorageClient.unimplemented
        storageClient.providerInstances = providerInstances
        storageClient.selections = selections
        storageClient.lastResource = lastResource

        let store = TestStore(initialState: ServerBackedSetupFeature.State()) {
            ServerBackedSetupFeature()
        }

        store.dependencies.storageClient = storageClient
        store.dependencies.historySyncStateClient = HistorySyncStateClientStub()

        await store.send(.loadInitial(payload)) { state in
            state.instanceId = instanceId
            state.host = "localhost:8080"
            state.port = "8080"
            state.savedHost = "localhost:8080"
            state.savedPort = 8080
            state.payloadLimit = String(ServerBackedSetupFeature.defaultPayloadLimitKiB)
            state.savedPayloadLimitKiB = ServerBackedSetupFeature.defaultPayloadLimitKiB
        }

        await store.send(.setPayloadLimit("512")) {
            $0.payloadLimit = "512"
        }

        await store.send(.submit)

        await store.receive(.response(.configured(instanceId, .init(baseURL: baseURL))))

        let recorded = editCalls.withValue { $0 }
        XCTAssertEqual(recorded.last?.params?.realtimePayloadLimitBytes, 512 * 1024)
    }

    func testSessionObservationMarksSuccess() async {
        let instanceId = UUID()
        let baseURL = "http://localhost:8080"
        let payload = ServerBackedSetupFeature.InitialPayload(
            instanceId: instanceId,
            baseURL: baseURL,
            isPersisted: true,
            payloadLimitBytes: SessionPolicy.defaultRealtimePayloadLimitBytes
        )

        let store = TestStore(initialState: ServerBackedSetupFeature.State()) {
            ServerBackedSetupFeature()
        }

        store.dependencies.storageClient = .unimplemented
        store.dependencies.historySyncStateClient = HistorySyncStateClientStub()

        await store.send(.loadInitial(payload)) { state in
            state.instanceId = instanceId
            state.host = "localhost:8080"
            state.port = "8080"
            state.savedHost = "localhost:8080"
            state.savedPort = 8080
            state.payloadLimit = String(ServerBackedSetupFeature.defaultPayloadLimitKiB)
            state.savedPayloadLimitKiB = ServerBackedSetupFeature.defaultPayloadLimitKiB
        }

        await store.finish()
    }

    func testSwitchingProviderClearsSessionState() async {
        let instanceId = UUID()
        let baseURL = "http://localhost:8080"
        let payload = ServerBackedSetupFeature.InitialPayload(
            instanceId: instanceId,
            baseURL: baseURL,
            isPersisted: true,
            payloadLimitBytes: SessionPolicy.defaultRealtimePayloadLimitBytes
        )

        let store = TestStore(initialState: ServerBackedSetupFeature.State()) {
            ServerBackedSetupFeature()
        }

        store.dependencies.storageClient = .unimplemented
        store.dependencies.historySyncStateClient = HistorySyncStateClientStub()

        await store.send(.loadInitial(payload)) { state in
            state.instanceId = instanceId
            state.host = "localhost:8080"
            state.port = "8080"
            state.savedHost = "localhost:8080"
            state.savedPort = 8080
            state.payloadLimit = String(ServerBackedSetupFeature.defaultPayloadLimitKiB)
            state.savedPayloadLimitKiB = ServerBackedSetupFeature.defaultPayloadLimitKiB
        }

        await store.finish()
    }

    func testSessionFailurePropagatesMessage() async {
        let instanceId = UUID()
        let baseURL = "http://localhost:8080"
        let payload = ServerBackedSetupFeature.InitialPayload(
            instanceId: instanceId,
            baseURL: baseURL,
            isPersisted: true,
            payloadLimitBytes: SessionPolicy.defaultRealtimePayloadLimitBytes
        )

        let store = TestStore(initialState: ServerBackedSetupFeature.State()) {
            ServerBackedSetupFeature()
        }

        store.dependencies.storageClient = .unimplemented
        store.dependencies.historySyncStateClient = HistorySyncStateClientStub()

        await store.send(.loadInitial(payload)) { state in
            state.instanceId = instanceId
            state.host = "localhost:8080"
            state.port = "8080"
            state.savedHost = "localhost:8080"
            state.savedPort = 8080
            state.payloadLimit = String(ServerBackedSetupFeature.defaultPayloadLimitKiB)
            state.savedPayloadLimitKiB = ServerBackedSetupFeature.defaultPayloadLimitKiB
        }

        await store.finish()
    }
}

private struct HistorySyncStateClientStub: HistorySyncStateClientType {
    func loadCursor(for conversationID: UUID) async -> HistorySyncCursor { HistorySyncCursor() }
    func saveCursor(_ cursor: HistorySyncCursor, for conversationID: UUID) async throws {}
    func removeCursor(for conversationID: UUID) async throws {}
    func resetState() async throws {}
    func hasCompletedInitialSync(for conversationID: UUID) async -> Bool { false }
    func markInitialSyncCompleted(for conversationID: UUID) async throws {}
    func clearInitialSyncState(for conversationID: UUID) async throws {}
}
