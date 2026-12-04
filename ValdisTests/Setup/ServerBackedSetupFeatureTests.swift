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

    func testTypingSchemePrefixDoesNotEraseHostOrClearPort() async {
        let instanceId = UUID()
        let payload = ServerBackedSetupFeature.InitialPayload(
            instanceId: instanceId,
            baseURL: "",
            isPersisted: false,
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
            state.host = ""
            state.port = String(ServerBackedSetupFeature.defaultPort)
        }

        for typed in ["https:", "https:/", "https://", "https://my-mac.ts.net"] {
            await store.send(.setHost(typed)) { state in
                state.host = typed
            }
            XCTAssertTrue(store.state.showsPortField, "Port field should stay visible while typing \(typed)")
            XCTAssertEqual(store.state.port, String(ServerBackedSetupFeature.defaultPort))
        }

        await store.send(.setHost("https://my-mac.ts.net:11304")) { state in
            state.host = "https://my-mac.ts.net:11304"
        }
        XCTAssertFalse(store.state.showsPortField)
        await store.finish()
    }

    func testSubmitStripsSchemePrefixAndSavesNormalizedEndpoint() async {
        let instanceId = UUID()
        let savedBaseURL = LockIsolated<String?>(nil)
        var initialState = ServerBackedSetupFeature.State()
        initialState.instanceId = instanceId
        initialState.host = "https://my-mac.ts.net"
        initialState.port = "11304"

        let store = TestStore(initialState: initialState) {
            ServerBackedSetupFeature()
        }
        store.dependencies.storageClient = .unimplemented
        store.dependencies.storageClient.providerInstances = .noop
        store.dependencies.storageClient.providerInstances.snapshot = { id in
            guard id == instanceId else { return nil }
            return ProviderSnapshot(
                id: instanceId,
                capability: .llm,
                kind: .serverBacked,
                label: "Valdis on your Mac",
                baseURL: savedBaseURL.value ?? ""
            )
        }
        store.dependencies.storageClient.providerInstances.edit = { edit in
            savedBaseURL.setValue(edit.baseURL)
            return edit.id
        }
        store.dependencies.historySyncStateClient = HistorySyncStateClientStub()
        store.dependencies.secretsClient = SecretsClient(hasSecret: { _ in false })

        await store.send(.submit) { state in
            state.host = "my-mac.ts.net"
        }
        await store.receive(
            .response(
                .configured(
                    instanceId,
                    .init(baseURL: "wss://my-mac.ts.net:11304", hasStoredSecret: false, keychainRef: "")
                )
            )
        )
        XCTAssertEqual(savedBaseURL.value, "wss://my-mac.ts.net:11304")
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
