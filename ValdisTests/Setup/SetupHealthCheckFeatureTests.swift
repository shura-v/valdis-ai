import XCTest
import ComposableArchitecture
@testable import Valdis

@MainActor
final class SetupHealthCheckFeatureTests: XCTestCase {
    func testMappingSessionFailuresToErrors() async {
        let store = TestStore(initialState: SetupHealthCheckFeature.State()) {
            SetupHealthCheckFeature()
        }

        await store.send(.llmStateUpdated(nil)) { state in
            if var item = state.items[id: .llm] {
                item.status = .error("Not configured")
                item.detail = "Not configured"
                state.items[id: .llm] = item
            }
        }

        await store.send(.sttStateUpdated(nil)) { state in
            if var item = state.items[id: .stt] {
                item.status = .error("Not configured")
                item.detail = "Not configured"
                state.items[id: .stt] = item
            }
        }

        await store.send(.ttsStateUpdated(nil)) { state in
            if var item = state.items[id: .tts] {
                item.status = .error("Not configured")
                item.detail = "Not configured"
                state.items[id: .tts] = item
            }
        }

        XCTAssertTrue(store.state.shouldShowOpenSettings)
        XCTAssertFalse(store.state.didAnnounceSuccess)
    }

    func testAllSessionsConnectedEmitsDelegateOnce() async {
        let provider = ProviderInstance.make(
            capability: .llm,
            providerKind: .serverBacked,
            label: "Remote"
        ).toSnapshot()
        let sttProvider = ProviderInstance.make(
            capability: .stt,
            providerKind: .whisper,
            label: "Whisper"
        ).toSnapshot()
        let ttsProvider = ProviderInstance.make(
            capability: .tts,
            providerKind: .apple,
            label: "Apple"
        ).toSnapshot()

        let llmState = SessionState(
            capability: .llm,
            provider: provider,
            phase: .connected,
            failure: nil
        )
        let sttState = SessionState(
            capability: .stt,
            provider: sttProvider,
            phase: .connected,
            failure: nil
        )
        let ttsState = SessionState(
            capability: .tts,
            provider: ttsProvider,
            phase: .connected,
            failure: nil
        )

        let store = TestStore(initialState: SetupHealthCheckFeature.State()) {
            SetupHealthCheckFeature()
        }

        await store.send(.llmStateUpdated(nil)) { state in
            if var item = state.items[id: .llm] {
                item.status = .error("Not configured")
                item.detail = "Not configured"
                state.items[id: .llm] = item
            }
        }
        await store.send(.sttStateUpdated(nil)) { state in
            if var item = state.items[id: .stt] {
                item.status = .error("Not configured")
                item.detail = "Not configured"
                state.items[id: .stt] = item
            }
        }
        await store.send(.ttsStateUpdated(nil)) { state in
            if var item = state.items[id: .tts] {
                item.status = .error("Not configured")
                item.detail = "Not configured"
                state.items[id: .tts] = item
            }
        }

        await store.send(.llmStateUpdated(llmState)) { state in
            if var item = state.items[id: .llm] {
                item.status = .ok
                item.detail = provider.displayName
                state.items[id: .llm] = item
            }
            state.didAnnounceSuccess = false
        }

        await store.send(.sttStateUpdated(sttState)) { state in
            if var item = state.items[id: .stt] {
                item.status = .ok
                item.detail = sttProvider.displayName
                state.items[id: .stt] = item
            }
            state.didAnnounceSuccess = false
        }

        await store.send(.ttsStateUpdated(ttsState)) { state in
            if var item = state.items[id: .tts] {
                item.status = .ok
                item.detail = ttsProvider.displayName
                state.items[id: .tts] = item
            }
            state.didAnnounceSuccess = true
        }

        await store.receive(.delegate(.finishedSuccessfully))
        XCTAssertTrue(store.state.isSuccessful)
        XCTAssertTrue(store.state.didAnnounceSuccess)

        // sending another connected update should not emit delegate again
        await store.send(.ttsStateUpdated(ttsState))
        XCTAssertTrue(store.state.didAnnounceSuccess)
    }

    func testFailedSessionShowsMessage() async {
        let now = Date()
        let provider = ProviderInstance.make(
            capability: .stt,
            providerKind: .whisper,
            label: "Whisper"
        ).toSnapshot()

        let failure = SessionFailure(
            reason: .explicitReset,
            message: "STT model is missing",
            occurredAt: now
        )

        let failedState = SessionState(
            capability: .stt,
            provider: provider,
            phase: .failed,
            failure: failure
        )

        let store = TestStore(initialState: SetupHealthCheckFeature.State()) {
            SetupHealthCheckFeature()
        }

        await store.send(.sttStateUpdated(failedState)) { state in
            if var item = state.items[id: .stt] {
                item.status = .error("STT model is missing")
                item.detail = "STT model is missing"
                state.items[id: .stt] = item
            }
            state.didAnnounceSuccess = false
        }

        XCTAssertTrue(store.state.shouldShowOpenSettings)
    }

    func testIdleLocalSessionCountsAsOk() async {
        let provider = ProviderInstance.make(
            capability: .stt,
            providerKind: .whisper,
            label: "Whisper"
        ).toSnapshot()

        let idleState = SessionState(
            capability: .stt,
            provider: provider,
            phase: .idle,
            failure: nil
        )

        let store = TestStore(initialState: SetupHealthCheckFeature.State()) {
            SetupHealthCheckFeature()
        }

        await store.send(.sttStateUpdated(idleState)) { state in
            if var item = state.items[id: .stt] {
                item.status = .ok
                item.detail = provider.displayName
                state.items[id: .stt] = item
            }
            state.didAnnounceSuccess = false
        }
    }
}
