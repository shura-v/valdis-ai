import ComposableArchitecture
import Foundation
import XCTest

@testable import Valdis

@MainActor
final class SetupHealthCheckFeatureTests: XCTestCase {
    func testLLMLocalModelSelectionMissingShowsError() async {
        let store = makeStore()
        let session = makeSession(capability: .llm, provider: makeProvider(.llm, .ollama, "Local"))
        let snapshot = makeSnapshot([
            .llm: makeChannel(.llm, session: session, resource: .missing("Model not selected"))
        ])

        await store.send(.snapshotUpdated(snapshot)) {
            $0.items[id: .llm]?.status = .error("Model not selected")
            $0.items[id: .llm]?.detail = "Model not selected"
        }
    }

    func testLLMLocalModelUnavailableWhenInventoryMissing() async {
        let store = makeStore()
        let provider = makeProvider(.llm, .ollama, "Local")
        let session = makeSession(
            capability: .llm,
            provider: provider,
            inventory: [.llmModel(id: "mistral")]
        )
        let snapshot = makeSnapshot([
            .llm: makeChannel(.llm, session: session, resource: .unavailable("Model unavailable"))
        ])

        await store.send(.snapshotUpdated(snapshot)) {
            $0.items[id: .llm]?.status = .error("Model unavailable")
            $0.items[id: .llm]?.detail = "Model unavailable"
        }
    }

    func testServerBackedLLMSucceedsWithoutSelection() async {
        let store = makeStore()
        let provider = makeProvider(.llm, .serverBacked, "Remote")
        let session = makeSession(capability: .llm, provider: provider)
        let snapshot = makeSnapshot([
            .llm: makeChannel(.llm, session: session, resource: .ok)
        ])

        await store.send(.snapshotUpdated(snapshot)) {
            $0.items[id: .llm]?.status = .ok
            $0.items[id: .llm]?.detail = "Remote"
        }
    }

    func testSTTRequiresModelSelection() async {
        let store = makeStore()
        let session = makeSession(capability: .stt, provider: makeProvider(.stt, .whisper, "Whisper"))
        let snapshot = makeSnapshot([
            .stt: makeChannel(.stt, session: session, resource: .missing("Transcription model not selected"))
        ])

        await store.send(.snapshotUpdated(snapshot)) {
            $0.items[id: .stt]?.status = .error("Transcription model not selected")
            $0.items[id: .stt]?.detail = "Transcription model not selected"
        }
    }

    func testTTSVoiceUnavailableWhenMissing() async {
        let store = makeStore()
        let provider = makeProvider(.tts, .apple, "Apple")
        let session = makeSession(
            capability: .tts,
            provider: provider,
            inventory: [.ttsVoice(.init(id: "en-US-Samantha", name: "Samantha", language: "en-US"))]
        )
        let snapshot = makeSnapshot([
            .tts: makeChannel(
                .tts,
                session: session,
                resource: .ok,
                params: .unavailable("Voice unavailable")
            )
        ])

        await store.send(.snapshotUpdated(snapshot)) {
            $0.items[id: .tts]?.status = .error("Voice unavailable")
            $0.items[id: .tts]?.detail = "Voice unavailable"
        }
    }

    func testTTSRespectsVoiceFromParams() async {
        let store = makeStore()
        let session = makeSession(capability: .tts, provider: makeProvider(.tts, .apple, "Apple"))
        let snapshot = makeSnapshot([
            .tts: makeChannel(.tts, session: session, resource: .ok, params: .ok)
        ])

        await store.send(.snapshotUpdated(snapshot)) {
            $0.items[id: .tts]?.status = .ok
            $0.items[id: .tts]?.detail = "Apple"
        }
    }

    func testTTSVoiceNotSelectedShowsError() async {
        let store = makeStore()
        let session = makeSession(capability: .tts, provider: makeProvider(.tts, .apple, "Apple"))
        let snapshot = makeSnapshot([
            .tts: makeChannel(
                .tts,
                session: session,
                resource: .ok,
                params: .missing("Voice not selected")
            )
        ])

        await store.send(.snapshotUpdated(snapshot)) {
            $0.items[id: .tts]?.status = .error("Voice not selected")
            $0.items[id: .tts]?.detail = "Voice not selected"
        }
    }

    func testTTSLanguageNotSelectedShowsError() async {
        let store = makeStore()
        let session = makeSession(capability: .tts, provider: makeProvider(.tts, .apple, "Apple"))
        let snapshot = makeSnapshot([
            .tts: makeChannel(
                .tts,
                session: session,
                resource: .missing("Language not selected"),
                params: .missing("Voice not selected")
            )
        ])

        await store.send(.snapshotUpdated(snapshot)) {
            $0.items[id: .tts]?.status = .error("Language not selected")
            $0.items[id: .tts]?.detail = "Language not selected"
        }
    }

    func testAnnouncesSuccessWhenAllCapabilitiesHealthy() async {
        let (store, clock) = makeStoreWithClock()
        let snapshot = makeSnapshot([
            .llm: makeChannel(.llm, session: makeSession(capability: .llm, provider: makeProvider(.llm, .ollama, "Ollama")), resource: .ok),
            .stt: makeChannel(.stt, session: makeSession(capability: .stt, provider: makeProvider(.stt, .whisper, "Whisper")), resource: .ok),
            .tts: makeChannel(.tts, session: makeSession(capability: .tts, provider: makeProvider(.tts, .apple, "Voice")), resource: .ok, params: .ok)
        ])

        await store.send(.snapshotUpdated(snapshot)) {
            $0.items[id: .llm]?.status = .ok
            $0.items[id: .llm]?.detail = "Ollama"
            $0.items[id: .stt]?.status = .ok
            $0.items[id: .stt]?.detail = "Whisper"
            $0.items[id: .tts]?.status = .ok
            $0.items[id: .tts]?.detail = "Voice"
            $0.didAnnounceSuccess = true
        }
        let delay: Duration = .milliseconds(303)
        await clock.advance(by: delay)
        await store.receive(.delegate(.finishedSuccessfully))
        XCTAssertTrue(store.state.didAnnounceSuccess)
    }

    func testSelectionChangeReevaluatesStatus() async {
        let store = makeStore()
        let provider = makeProvider(.stt, .whisper, "Whisper")
        let session = makeSession(capability: .stt, provider: provider)

        let pending = makeSnapshot([
            .stt: makeChannel(.stt, session: session, resource: .missing("Transcription model not selected"))
        ])
        await store.send(.snapshotUpdated(pending)) {
            $0.items[id: .stt]?.status = .error("Transcription model not selected")
            $0.items[id: .stt]?.detail = "Transcription model not selected"
        }

        let resolved = makeSnapshot([
            .stt: makeChannel(.stt, session: session, resource: .ok)
        ])
        await store.send(.snapshotUpdated(resolved)) {
            $0.items[id: .stt]?.status = .ok
            $0.items[id: .stt]?.detail = "Whisper"
        }
    }

    func testStartSubscribesToAggregatorStream() async {
        let harness = SetupAggregatorHarness()
        let store = makeStore(harness: harness)

        await store.send(.start)
        await store.receive(.snapshotUpdated(harness.initialSnapshot))

        let provider = makeProvider(.llm, .ollama, "Local")
        let session = makeSession(capability: .llm, provider: provider)
        let snapshot = makeSnapshot([
            .llm: makeChannel(.llm, session: session, resource: .missing("Model not selected"))
        ])
        harness.yield(snapshot)

        await store.receive(.snapshotUpdated(snapshot)) {
            $0.items[id: .llm]?.status = .error("Model not selected")
            $0.items[id: .llm]?.detail = "Model not selected"
        }

        await store.send(.cancel)
        await store.finish()
    }

    func testHealthCheckShowsLocationPermissionErrorWhenNearbyPlacesToolEnabled() async {
        let store = makeStore()

        await store.send(.useToolsChanged(true)) {
            $0.useTools = true
        }
        await store.send(.enabledLocalToolsChanged(["nearby_places"])) {
            $0.enabledLocalToolIDs = ["nearby_places"]
            $0.toolsItem = .init(
                id: .tools,
                title: "Tools",
                symbolSystemName: "location.fill",
                status: .error("Location access denied. Allow it in Settings."),
                detail: "Location access denied. Allow it in Settings."
            )
        }
        await store.send(.locationAuthorizationChanged(.denied)) {
            $0.locationAuthorizationStatus = .denied
            $0.toolsItem?.status = .error("Location access denied. Allow it in Settings.")
            $0.toolsItem?.detail = "Location access denied. Allow it in Settings."
        }
    }

    func testHealthCheckHidesToolsItemWhenToolsDisabled() async {
        let store = makeStore()

        await store.send(.enabledLocalToolsChanged(["nearby_places"])) {
            $0.enabledLocalToolIDs = ["nearby_places"]
            $0.toolsItem = .init(
                id: .tools,
                title: "Tools",
                symbolSystemName: "location.fill",
                status: .error("Location access denied. Allow it in Settings."),
                detail: "Location access denied. Allow it in Settings."
            )
        }
        await store.send(.useToolsChanged(false)) {
            $0.useTools = false
            $0.toolsItem = nil
        }
    }

    func testHealthCheckShowsToolsReadyWhenNoLocationPermissionIsNeeded() async {
        let store = makeStore()

        await store.send(.useToolsChanged(true)) {
            $0.useTools = true
            $0.toolsItem = .init(
                id: .tools,
                title: "Tools",
                symbolSystemName: "location.fill",
                status: .ok,
                detail: "Tools ready"
            )
        }
        await store.send(.enabledLocalToolsChanged(["current_date_time"])) {
            $0.enabledLocalToolIDs = ["current_date_time"]
            $0.toolsItem = .init(
                id: .tools,
                title: "Tools",
                symbolSystemName: "location.fill",
                status: .ok,
                detail: "Tools ready"
            )
        }
    }

    func testHealthCheckDeniedBlocksSuccess() async {
        let (store, clock) = makeStoreWithClock()
        let snapshot = makeSnapshot([
            .llm: makeChannel(.llm, session: makeSession(capability: .llm, provider: makeProvider(.llm, .ollama, "Ollama")), resource: .ok),
            .stt: makeChannel(.stt, session: makeSession(capability: .stt, provider: makeProvider(.stt, .whisper, "Whisper")), resource: .ok),
            .tts: makeChannel(.tts, session: makeSession(capability: .tts, provider: makeProvider(.tts, .apple, "Voice")), resource: .ok, params: .ok)
        ])

        await store.send(.enabledLocalToolsChanged(["nearby_places"])) {
            $0.enabledLocalToolIDs = ["nearby_places"]
            $0.toolsItem = .init(
                id: .tools,
                title: "Tools",
                symbolSystemName: "location.fill",
                status: .error("Location access denied. Allow it in Settings."),
                detail: "Location access denied. Allow it in Settings."
            )
        }
        await store.send(.locationAuthorizationChanged(.denied)) {
            $0.locationAuthorizationStatus = .denied
        }
        await store.send(.snapshotUpdated(snapshot)) {
            $0.items[id: .llm]?.status = .ok
            $0.items[id: .llm]?.detail = "Ollama"
            $0.items[id: .stt]?.status = .ok
            $0.items[id: .stt]?.detail = "Whisper"
            $0.items[id: .tts]?.status = .ok
            $0.items[id: .tts]?.detail = "Voice"
        }

        await clock.advance(by: .milliseconds(303))
        XCTAssertFalse(store.state.didAnnounceSuccess)
        XCTAssertEqual(store.state.toolsItem?.status, .error("Location access denied. Allow it in Settings."))
    }

    func testFirstFailedStepPrefersCapabilityBeforeTools() async {
        let store = makeStore()
        let session = makeSession(capability: .llm, provider: makeProvider(.llm, .ollama, "Local"))
        let snapshot = makeSnapshot([
            .llm: makeChannel(.llm, session: session, resource: .missing("Model not selected"))
        ])

        await store.send(.enabledLocalToolsChanged(["nearby_places"])) {
            $0.enabledLocalToolIDs = ["nearby_places"]
            $0.toolsItem = .init(
                id: .tools,
                title: "Tools",
                symbolSystemName: "location.fill",
                status: .error("Location access denied. Allow it in Settings."),
                detail: "Location access denied. Allow it in Settings."
            )
        }
        await store.send(.snapshotUpdated(snapshot)) {
            $0.items[id: .llm]?.status = .error("Model not selected")
            $0.items[id: .llm]?.detail = "Model not selected"
        }

        XCTAssertEqual(store.state.firstFailedStep, .llm)
    }

    func testFirstFailedStepFallsBackToTools() async {
        let store = makeStore()

        await store.send(.enabledLocalToolsChanged(["nearby_places"])) {
            $0.enabledLocalToolIDs = ["nearby_places"]
            $0.toolsItem = .init(
                id: .tools,
                title: "Tools",
                symbolSystemName: "location.fill",
                status: .error("Location access denied. Allow it in Settings."),
                detail: "Location access denied. Allow it in Settings."
            )
        }
        await store.send(.locationAuthorizationChanged(.denied)) {
            $0.locationAuthorizationStatus = .denied
            $0.toolsItem?.status = .error("Location access denied. Allow it in Settings.")
            $0.toolsItem?.detail = "Location access denied. Allow it in Settings."
        }

        XCTAssertEqual(store.state.firstFailedStep, .tools)
    }
}

@MainActor
private func makeStore(
    harness: SetupAggregatorHarness? = nil
) -> TestStore<SetupHealthCheckFeature.State, SetupHealthCheckFeature.Action> {
    let (store, _) = makeStoreWithClock(harness: harness)
    return store
}

@MainActor
private func makeStoreWithClock(
    harness: SetupAggregatorHarness? = nil
) -> (TestStore<SetupHealthCheckFeature.State, SetupHealthCheckFeature.Action>, TestClock<Duration>) {
    let clock = TestClock<Duration>()
    let store = TestStore(initialState: SetupHealthCheckFeature.State()) {
        SetupHealthCheckFeature()
    } withDependencies: {
        if let harness {
            $0.setupAggregator = harness.client
        } else {
            $0.setupAggregator = .test()
        }
        $0.continuousClock = clock
    }
    return (store, clock)
}

private func makeSnapshot(
    _ channels: [SetupHealthCheckKind: SetupAggregator.CapabilityChannels]
) -> SetupAggregator.Snapshot {
    SetupAggregator.Snapshot(channels: channels)
}

private func makeChannel(
    _ kind: SetupHealthCheckKind,
    session: SessionState?,
    resourceID: String? = nil,
    resource: SetupAggregator.ChannelStatus,
    params: SetupAggregator.ChannelStatus = .notApplicable
) -> SetupAggregator.CapabilityChannels {
    SetupAggregator.CapabilityChannels(
        kind: kind,
        session: session,
        resourceID: resourceID,
        resource: resource,
        params: params
    )
}

private func makeSession(
    capability: Capability,
    provider: ProviderSnapshot,
    phase: SessionPhase = .connected,
    inventory: [CapabilityInventoryItem] = []
) -> SessionState {
    SessionState(
        capability: capability,
        provider: provider,
        phase: phase,
        failure: nil,
        inventory: inventory
    )
}

private func makeProvider(
    _ capability: Capability,
    _ kind: ProviderKind,
    _ label: String
) -> ProviderSnapshot {
    ProviderSnapshot(
        id: UUID(),
        capability: capability,
        kind: kind,
        label: label,
        baseURL: ""
    )
}

private final class SetupAggregatorHarness {
    let client: SetupAggregatorClient
    let initialSnapshot = SetupAggregator.Snapshot(channels: [:])
    private let continuation: AsyncStream<SetupAggregator.Snapshot>.Continuation

    init() {
        let pair = AsyncStream<SetupAggregator.Snapshot>.makeStream(bufferingPolicy: .unbounded)
        continuation = pair.continuation
        client = .test(
            start: {},
            stop: { pair.continuation.finish() },
            subscribe: {
                pair.continuation.yield(SetupAggregator.Snapshot(channels: [:]))
                return pair.stream
            },
            current: {
                SetupAggregator.Snapshot(channels: [:])
            }
        )
    }

    func yield(_ snapshot: SetupAggregator.Snapshot) {
        continuation.yield(snapshot)
    }
}
