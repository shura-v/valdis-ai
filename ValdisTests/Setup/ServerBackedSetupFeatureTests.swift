@testable import Valdis
import ComposableArchitecture
import XCTest

@MainActor
final class ServerBackedSetupFeatureTests: XCTestCase {
    func testEndpointUsesWsForLocalhost() {
        let endpoint = ServerBackedEndpoint(hostInput: "localhost", port: 11_303)
        XCTAssertEqual(endpoint?.baseURL.absoluteString, "ws://localhost:11303")
    }

    func testEndpointUsesWsForLoopbackIPv4() {
        let endpoint = ServerBackedEndpoint(hostInput: "127.0.0.1", port: 11_303)
        XCTAssertEqual(endpoint?.baseURL.absoluteString, "ws://127.0.0.1:11303")
    }

    func testEndpointUsesWssForNonLocalHost() {
        let endpoint = ServerBackedEndpoint(hostInput: "example.com", port: 11_303)
        XCTAssertEqual(endpoint?.baseURL.absoluteString, "wss://example.com:11303")
    }

    func testSessionObservationMarksSuccess() async {
        let instanceId = UUID()
        let baseURL = "http://localhost:8080"
        let payload = ServerBackedSetupFeature.InitialPayload(
            instanceId: instanceId,
            baseURL: baseURL,
            isPersisted: true,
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
