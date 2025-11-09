@testable import Valdis
import ComposableArchitecture
import Foundation
import XCTest

@MainActor
final class SessionStateFeatureTests: XCTestCase {
    func testTaskStartsObserversAndUpdatesState() async throws {
        let store = TestStore(initialState: SessionStateFeature.State()) {
            SessionStateFeature()
        }

        var capabilitySessions = CapabilitySessionsClient.noop
        let continuations = LockIsolated<[Capability: AsyncStream<SessionState>.Continuation]>([:])
        capabilitySessions.observeStream = { capability, _ in
            AsyncStream { continuation in
                continuations.withValue { storage in
                    storage[capability] = continuation
                }
            }
        }
        store.dependencies.capabilitySessions = capabilitySessions

        await store.send(.task) { state in
            state.isObserving = true
        }

        await Task.yield()
        await Task.yield()

        let llmStream = try XCTUnwrap(continuations.value[.llm])
        let sttStream = try XCTUnwrap(continuations.value[.stt])
        let ttsStream = try XCTUnwrap(continuations.value[.tts])

        let llmState = makeSessionState(capability: .llm, phase: .connecting, timestamp: 1)
        llmStream.yield(llmState)
        await store.receive(
            ._sessionStateChanged(capability: .llm, state: llmState)
        ) { state in
            state.llm = llmState
        }

        let sttState = makeSessionState(capability: .stt, phase: .connected, timestamp: 2)
        sttStream.yield(sttState)
        await store.receive(
            ._sessionStateChanged(capability: .stt, state: sttState)
        ) { state in
            state.stt = sttState
        }

        let ttsState = makeSessionState(capability: .tts, phase: .failed, timestamp: 3)
        ttsStream.yield(ttsState)
        await store.receive(
            ._sessionStateChanged(capability: .tts, state: ttsState)
        ) { state in
            state.tts = ttsState
        }

        llmStream.finish()
        sttStream.finish()
        ttsStream.finish()
        await store.finish()
    }

    func testTaskIsIdempotent() async {
        let store = TestStore(initialState: SessionStateFeature.State()) {
            SessionStateFeature()
        }

        let observeCounts = LockIsolated<[Capability: Int]>([:])
        var capabilitySessions = CapabilitySessionsClient.noop
        capabilitySessions.observeStream = { capability, _ in
            observeCounts.withValue { storage in
                storage[capability, default: 0] += 1
            }
            return AsyncStream { continuation in
                continuation.finish()
            }
        }
        store.dependencies.capabilitySessions = capabilitySessions

        await store.send(.task) { state in
            state.isObserving = true
        }
        await store.send(.task)

        await store.finish()

        let counts = observeCounts.value
        XCTAssertEqual(counts[.llm], 1)
        XCTAssertEqual(counts[.stt], 1)
        XCTAssertEqual(counts[.tts], 1)
    }
}

private func makeSessionState(
    capability: Capability,
    phase: SessionPhase,
    timestamp: TimeInterval
) -> SessionState {
    SessionState(
        capability: capability,
        connectionId: UUID(),
        provider: nil,
        phase: phase,
        lastTransitionAt: Date(timeIntervalSince1970: timestamp),
        failure: nil
    )
}
