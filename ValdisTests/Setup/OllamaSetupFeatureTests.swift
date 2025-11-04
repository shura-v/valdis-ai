@testable import Valdis
import ComposableArchitecture
import XCTest

@MainActor
final class OllamaSetupFeatureTests: XCTestCase {
    func testSessionObservationMarksSuccess() async {
        let instanceId = UUID()
        let snapshot = ProviderSnapshot(
            id: instanceId,
            capability: .llm,
            kind: .ollama,
            label: "Ollama",
            baseURL: "http://localhost:11434",
            authKind: .bearer,
            keychainRef: "kc.test",
            updatedAt: .init()
        )

        let payload = OllamaSetupFeature.InitialPayload(
            instanceId: snapshot.id,
            providerKind: snapshot.kind,
            baseURL: snapshot.baseURL,
            keychainRef: snapshot.keychainRef,
            hasStoredSecret: false,
            authKind: snapshot.authKind
        )

        let store = TestStore(initialState: OllamaSetupFeature.State()) {
            OllamaSetupFeature()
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
        store.dependencies.secretsClient = .unimplemented

        await store.send(.loadInitial(payload)) { state in
            state.instanceId = snapshot.id
            state.providerKind = snapshot.kind
            state.baseURL = snapshot.baseURL
            state.keychainRef = snapshot.keychainRef
            state.hasStoredSecret = false
            state.status = .idle
            state.isValid = false
            state.sessionPhase = .idle
            state.sessionFailureMessage = nil
        }

        let connectedState = SessionState(
            capability: .llm,
            connectionId: UUID(),
            provider: snapshot,
            phase: .connected,
            revision: 1,
            lastTransitionAt: .init(),
            failure: nil
        )

        continuation.yield(connectedState)

        await store.receive(.sessionStateChanged(connectedState)) { state in
            state.sessionPhase = .connected
            state.sessionFailureMessage = nil
            state.isChecking = false
            state.status = .success
            state.isValid = true
        }

        continuation.finish()
        await store.finish()
    }

    func testSwitchingProviderClearsSessionState() async {
        let instanceId = UUID()
        let snapshot = ProviderSnapshot(
            id: instanceId,
            capability: .llm,
            kind: .ollama,
            label: "Ollama",
            baseURL: "http://localhost:11434",
            authKind: .bearer,
            keychainRef: "kc.test",
            updatedAt: .init()
        )

        let payload = OllamaSetupFeature.InitialPayload(
            instanceId: snapshot.id,
            providerKind: snapshot.kind,
            baseURL: snapshot.baseURL,
            keychainRef: snapshot.keychainRef,
            hasStoredSecret: false,
            authKind: snapshot.authKind
        )

        let store = TestStore(initialState: OllamaSetupFeature.State()) {
            OllamaSetupFeature()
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
        store.dependencies.secretsClient = .unimplemented

        await store.send(.loadInitial(payload)) { state in
            state.instanceId = snapshot.id
            state.providerKind = snapshot.kind
            state.baseURL = snapshot.baseURL
            state.keychainRef = snapshot.keychainRef
            state.hasStoredSecret = false
            state.status = .idle
            state.isValid = false
            state.sessionPhase = .idle
            state.sessionFailureMessage = nil
        }

        let connectedState = SessionState(
            capability: .llm,
            connectionId: UUID(),
            provider: snapshot,
            phase: .connected,
            revision: 1,
            lastTransitionAt: .init(),
            failure: nil
        )
        continuation.yield(connectedState)
        await store.receive(.sessionStateChanged(connectedState)) { state in
            state.sessionPhase = .connected
            state.sessionFailureMessage = nil
            state.isChecking = false
            state.status = .success
            state.isValid = true
        }

        let otherSnapshot = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .ollama,
            label: "Other",
            baseURL: "http://localhost:11435",
            authKind: .bearer,
            keychainRef: "kc.other",
            updatedAt: .init()
        )
        let otherState = SessionState(
            capability: .llm,
            connectionId: UUID(),
            provider: otherSnapshot,
            phase: .connected,
            revision: 2,
            lastTransitionAt: .init(),
            failure: nil
        )

        continuation.yield(otherState)
        await store.receive(.sessionStateChanged(nil)) { state in
            state.sessionPhase = .idle
            state.sessionFailureMessage = nil
            state.isChecking = false
            state.status = .idle
            state.isValid = false
        }

        continuation.finish()
        await store.finish()
    }

    func testSessionFailurePropagatesMessage() async {
        let instanceId = UUID()
        let snapshot = ProviderSnapshot(
            id: instanceId,
            capability: .llm,
            kind: .ollama,
            label: "Ollama",
            baseURL: "http://localhost:11434",
            authKind: .bearer,
            keychainRef: "kc.test",
            updatedAt: .init()
        )

        let payload = OllamaSetupFeature.InitialPayload(
            instanceId: snapshot.id,
            providerKind: snapshot.kind,
            baseURL: snapshot.baseURL,
            keychainRef: snapshot.keychainRef,
            hasStoredSecret: false,
            authKind: snapshot.authKind
        )

        let store = TestStore(initialState: OllamaSetupFeature.State()) {
            OllamaSetupFeature()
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
        store.dependencies.secretsClient = .unimplemented

        await store.send(.loadInitial(payload)) { state in
            state.instanceId = snapshot.id
            state.providerKind = snapshot.kind
            state.baseURL = snapshot.baseURL
            state.keychainRef = snapshot.keychainRef
            state.hasStoredSecret = false
            state.status = .idle
            state.isValid = false
            state.sessionPhase = .idle
            state.sessionFailureMessage = nil
        }

        let failure = SessionFailure(
            reason: .networkLost,
            message: "Connection dropped",
            occurredAt: .init()
        )

        let failedState = SessionState(
            capability: .llm,
            connectionId: UUID(),
            provider: snapshot,
            phase: .failed,
            revision: 3,
            lastTransitionAt: .init(),
            failure: failure
        )

        continuation.yield(failedState)
        await store.receive(.sessionStateChanged(failedState)) { state in
            state.sessionPhase = .failed
            state.sessionFailureMessage = failure.message
            state.isChecking = false
            state.status = .failure("Connection dropped")
            state.isValid = false
        }

        continuation.finish()
        await store.finish()
    }
}
