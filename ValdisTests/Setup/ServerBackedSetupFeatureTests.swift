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
            isPersisted: true
        )

        let store = TestStore(initialState: ServerBackedSetupFeature.State()) {
            ServerBackedSetupFeature()
        }

        let (stream, continuation) = AsyncStream.makeStream(of: SessionState.self)
        var setupSessions = SetupSessionsClient.unimplemented
        setupSessions.observeStream = { capability, replay in
            XCTAssertEqual(capability, .llm)
            XCTAssertTrue(replay)
            return stream
        }
        store.dependencies.setupSessions = setupSessions
        store.dependencies.storageClient = .unimplemented
        store.dependencies.historySyncStateClient = HistorySyncStateClientStub()

        await store.send(.loadInitial(payload)) { state in
            state.instanceId = instanceId
            state.host = "localhost:8080"
            state.port = "8080"
            state.savedHost = "localhost:8080"
            state.savedPort = 8080
            state.status = .success
            state.isValid = true
            state.sessionPhase = .idle
            state.sessionFailureMessage = nil
        }

        let provider = ProviderSnapshot(
            id: instanceId,
            capability: .llm,
            kind: .serverBacked,
            label: "Remote",
            baseURL: baseURL,
            authKind: .none,
            keychainRef: "",
            updatedAt: .init()
        )
        let connectedState = SessionState(
            capability: .llm,
            connectionId: UUID(),
            provider: provider,
            phase: .connected,
            revision: 1,
            lastTransitionAt: .init(),
            failure: nil
        )

        continuation.yield(connectedState)
        await store.receive(.sessionStateChanged(connectedState)) { state in
            state.sessionPhase = .connected
            state.sessionFailureMessage = nil
            state.status = .success
            state.isValid = true
        }

        continuation.finish()
        await store.finish()
    }

    func testSwitchingProviderClearsSessionState() async {
        let instanceId = UUID()
        let baseURL = "http://localhost:8080"
        let payload = ServerBackedSetupFeature.InitialPayload(
            instanceId: instanceId,
            baseURL: baseURL,
            isPersisted: true
        )

        let store = TestStore(initialState: ServerBackedSetupFeature.State()) {
            ServerBackedSetupFeature()
        }

        let (stream, continuation) = AsyncStream.makeStream(of: SessionState.self)
        var setupSessions = SetupSessionsClient.unimplemented
        setupSessions.observeStream = { capability, replay in
            XCTAssertEqual(capability, .llm)
            XCTAssertTrue(replay)
            return stream
        }
        store.dependencies.setupSessions = setupSessions
        store.dependencies.storageClient = .unimplemented
        store.dependencies.historySyncStateClient = HistorySyncStateClientStub()

        await store.send(.loadInitial(payload)) { state in
            state.instanceId = instanceId
            state.host = "localhost:8080"
            state.port = "8080"
            state.savedHost = "localhost:8080"
            state.savedPort = 8080
            state.status = .success
            state.isValid = true
            state.sessionPhase = .idle
            state.sessionFailureMessage = nil
        }

        let provider = ProviderSnapshot(
            id: instanceId,
            capability: .llm,
            kind: .serverBacked,
            label: "Remote",
            baseURL: baseURL,
            authKind: .none,
            keychainRef: "",
            updatedAt: .init()
        )
        let connectedState = SessionState(
            capability: .llm,
            connectionId: UUID(),
            provider: provider,
            phase: .connected,
            revision: 1,
            lastTransitionAt: .init(),
            failure: nil
        )
        continuation.yield(connectedState)
        await store.receive(.sessionStateChanged(connectedState)) { state in
            state.sessionPhase = .connected
            state.sessionFailureMessage = nil
            state.status = .success
            state.isValid = true
        }

        let otherProvider = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .serverBacked,
            label: "Replica",
            baseURL: "http://replica:9000",
            authKind: .none,
            keychainRef: "",
            updatedAt: .init()
        )
        let otherState = SessionState(
            capability: .llm,
            connectionId: UUID(),
            provider: otherProvider,
            phase: .connected,
            revision: 2,
            lastTransitionAt: .init(),
            failure: nil
        )

        continuation.yield(otherState)
        await store.receive(.sessionStateChanged(nil)) { state in
            state.sessionPhase = .idle
            state.sessionFailureMessage = nil
            state.status = .idle
            state.isValid = false
        }

        continuation.finish()
        await store.finish()
    }

    func testSessionFailurePropagatesMessage() async {
        let instanceId = UUID()
        let baseURL = "http://localhost:8080"
        let payload = ServerBackedSetupFeature.InitialPayload(
            instanceId: instanceId,
            baseURL: baseURL,
            isPersisted: true
        )

        let store = TestStore(initialState: ServerBackedSetupFeature.State()) {
            ServerBackedSetupFeature()
        }

        let (stream, continuation) = AsyncStream.makeStream(of: SessionState.self)
        var setupSessions = SetupSessionsClient.unimplemented
        setupSessions.observeStream = { capability, replay in
            XCTAssertEqual(capability, .llm)
            XCTAssertTrue(replay)
            return stream
        }
        store.dependencies.setupSessions = setupSessions
        store.dependencies.storageClient = .unimplemented
        store.dependencies.historySyncStateClient = HistorySyncStateClientStub()

        await store.send(.loadInitial(payload)) { state in
            state.instanceId = instanceId
            state.host = "localhost:8080"
            state.port = "8080"
            state.savedHost = "localhost:8080"
            state.savedPort = 8080
            state.status = .success
            state.isValid = true
            state.sessionPhase = .idle
            state.sessionFailureMessage = nil
        }

        let provider = ProviderSnapshot(
            id: instanceId,
            capability: .llm,
            kind: .serverBacked,
            label: "Remote",
            baseURL: baseURL,
            authKind: .none,
            keychainRef: "",
            updatedAt: .init()
        )
        let failure = SessionFailure(
            reason: .networkLost,
            message: "Server unreachable",
            occurredAt: .init()
        )
        let failedState = SessionState(
            capability: .llm,
            connectionId: UUID(),
            provider: provider,
            phase: .failed,
            revision: 2,
            lastTransitionAt: .init(),
            failure: failure
        )

        continuation.yield(failedState)
        await store.receive(.sessionStateChanged(failedState)) { state in
            state.sessionPhase = .failed
            state.sessionFailureMessage = failure.message
            state.status = .failure("Server unreachable")
            state.isValid = false
        }

        continuation.finish()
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
