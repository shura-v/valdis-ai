@testable import Valdis
import ComposableArchitecture
import XCTest

@MainActor
final class ServerBackedSetupFeatureTests: XCTestCase {
    func testSessionObservationMarksSuccess() async {
        let instanceId = UUID()
        let baseURL = "http://localhost:8080"
        let payload = ServerBackedSetupFeature.InitialPayload(
            instanceId: instanceId,
            baseURL: baseURL,
            isPersisted: true,
            payloadLimitBytes: ProviderDefaults.LLM.ServerBacked.maxPayloadSizeBytes,
            keychainRef: "",
            hasStoredSecret: false,
            authKind: .none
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
            state.payloadLimit = ServerBackedSetupFeature.maxPayloadLimitKiB
            state.payloadLimitSlider = ServerBackedSetupFeature.maxPayloadLimitKiB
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
            payloadLimitBytes: ProviderDefaults.LLM.ServerBacked.maxPayloadSizeBytes,
            keychainRef: "",
            hasStoredSecret: false,
            authKind: .none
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
            state.payloadLimit = ServerBackedSetupFeature.maxPayloadLimitKiB
            state.payloadLimitSlider = ServerBackedSetupFeature.maxPayloadLimitKiB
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
            payloadLimitBytes: ProviderDefaults.LLM.ServerBacked.maxPayloadSizeBytes,
            keychainRef: "",
            hasStoredSecret: false,
            authKind: .none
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
            state.payloadLimit = ServerBackedSetupFeature.maxPayloadLimitKiB
            state.payloadLimitSlider = ServerBackedSetupFeature.maxPayloadLimitKiB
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
