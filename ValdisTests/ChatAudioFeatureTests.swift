import ComposableArchitecture
import Foundation
import XCTest
@testable import Valdis

@MainActor
final class ChatAudioFeatureTests: XCTestCase {
    func testRecordHappyPathAutoSend() async {
        let snapshotStream = AsyncStream<SetupAggregator.Snapshot>.makeStream()
        let sessionStream = AsyncStream<SessionState>.makeStream()
        let startCount = LockedValue(0)
        let stopCount = LockedValue(0)

        let setupAggregator = SetupAggregatorClient.test(
            start: { startCount.withValue { $0 += 1 } },
            stop: { stopCount.withValue { $0 += 1 } },
            subscribe: { snapshotStream.stream },
            current: { SetupAggregator.Snapshot(channels: [:]) }
        )

        var capabilitySessions = CapabilitySessionsClient.noop
        capabilitySessions.observeStream = { capability, _ in
            XCTAssertEqual(capability, .stt)
            return sessionStream.stream
        }

        let sttSelection = RoleSelectionRecord(
            capability: .stt,
            instanceId: UUID(),
            resourceID: "whisper-medium",
            paramsJSON: Data(),
            updatedAt: .now
        )
        let ttsSelection = RoleSelectionRecord(
            capability: .tts,
            instanceId: UUID(),
            resourceID: "en-US",
            paramsJSON: Data(),
            updatedAt: .now
        )

        let capabilityEntries: [Capability: CapabilityStore.State.Entry] = [
            .stt: .init(selection: sttSelection, provider: nil, providers: [], installables: []),
            .tts: .init(selection: ttsSelection, provider: nil, providers: [], installables: [])
        ]

        let partial = TranscriptionEvent.Snapshot(text: "hel", segments: [], languageCode: "en")
        let final = TranscriptionEvent.Snapshot(text: "hello world", segments: [], languageCode: "en")
        let events: [TranscriptionEvent] = [.partial(partial), .final(final)]

        let store = TestStore(initialState: ChatAudioFeature.State()) {
            ChatAudioFeature()
        } withDependencies: {
            $0.setupAggregator = setupAggregator
            $0.capabilitySessions = capabilitySessions
            $0.whisperTranscriber = .deterministic(events: events)
            $0.capabilityStoreDependency = .mock(entries: capabilityEntries)
        }

        await store.send(.onAppear) {
            $0.isObserving = true
        }
        XCTAssertEqual(startCount.get(), 1)

        let sessionState = makeSessionState(
            phase: .connected,
            providerKind: .whisper,
            inventory: [CapabilityInventoryItem.sttModel(id: "whisper-medium", displayName: nil, isDefault: true)]
        )
        let snapshot = makeSnapshot(session: sessionState, resource: .ok)
        snapshotStream.continuation.yield(snapshot)
        sessionStream.continuation.yield(sessionState)

        await store.receive(.setupSnapshotUpdated(snapshot)) {
            $0.sttSnapshot = snapshot
        }
        await store.receive(.sttSessionUpdated(sessionState)) {
            $0.sessionState = sessionState
        }

        await store.send(.recordButtonTapped) {
            $0.mode = .recording
            $0.isRecording = true
        }

        await store.receive(._preparedModel("whisper-medium")) {
            $0.lastModelID = "whisper-medium"
        }
        await store.receive(._permissionStatusChanged(.granted)) {
            $0.permissionStatus = .granted
        }
        await store.receive(.transcriptionEvent(.partial(partial))) {
            $0.permissionStatus = .granted
            $0.transcript = "hel"
        }

        await store.receive(.transcriptionEvent(.final(final))) {
            $0.transcript = "hello world"
            $0.isRecording = false
            $0.mode = .reviewing
        }

        await store.receive(.commitTranscript) {
            $0.transcript = ""
            $0.mode = .idle
        }

        await store.receive(.delegate(.sendMessage("hello world")))
        await store.receive(.transcriptionEvent(.finished))

        await store.send(.onDisappear) {
            $0.isObserving = false
            $0.error = nil
        }
        XCTAssertEqual(stopCount.get(), 1)

        snapshotStream.continuation.finish()
        sessionStream.continuation.finish()
    }

    func testRecordButtonFailsWhenSetupMissing() async {
        let snapshotStream = AsyncStream<SetupAggregator.Snapshot>.makeStream()
        let sessionStream = AsyncStream<SessionState>.makeStream()

        let setupAggregator = SetupAggregatorClient.test(
            start: {},
            stop: {},
            subscribe: { snapshotStream.stream },
            current: { SetupAggregator.Snapshot(channels: [:]) }
        )
        var capabilitySessions = CapabilitySessionsClient.noop
        capabilitySessions.observeStream = { _, _ in sessionStream.stream }

        let store = TestStore(initialState: ChatAudioFeature.State()) {
            ChatAudioFeature()
        } withDependencies: {
            $0.setupAggregator = setupAggregator
            $0.capabilitySessions = capabilitySessions
            $0.whisperTranscriber = .test()
            $0.capabilityStoreDependency = .mock(entries: [:])
        }

        await store.send(.onAppear) {
            $0.isObserving = true
        }

        let sessionState = makeSessionState(phase: .connected, providerKind: .whisper, inventory: [])
        let snapshot = makeSnapshot(session: sessionState, resource: .missing("Model not selected"))
        snapshotStream.continuation.yield(snapshot)
        sessionStream.continuation.yield(sessionState)
        await store.receive(.setupSnapshotUpdated(snapshot)) {
            $0.sttSnapshot = snapshot
        }
        await store.receive(.sttSessionUpdated(sessionState)) {
            $0.sessionState = sessionState
        }

        await store.send(.recordButtonTapped) {
            $0.error = "Model not selected"
            $0.mode = .idle
        }

        await store.send(.onDisappear) {
            $0.isObserving = false
            $0.error = nil
        }
        snapshotStream.continuation.finish()
        sessionStream.continuation.finish()
    }

    func testCancelResetsStateAndResetsClient() async {
        let snapshotStream = AsyncStream<SetupAggregator.Snapshot>.makeStream()
        let sessionStream = AsyncStream<SessionState>.makeStream()
        let eventsStream = AsyncStream<TranscriptionEvent>.makeStream()
        let didReset = LockedValue(0)

        let setupAggregator = SetupAggregatorClient.test(
            start: {},
            stop: {},
            subscribe: { snapshotStream.stream },
            current: { SetupAggregator.Snapshot(channels: [:]) }
        )

        var capabilitySessions = CapabilitySessionsClient.noop
        capabilitySessions.observeStream = { _, _ in sessionStream.stream }

        let sttSelection = RoleSelectionRecord(
            capability: .stt,
            instanceId: UUID(),
            resourceID: "whisper-small",
            paramsJSON: Data(),
            updatedAt: .now
        )
        let ttsSelection = RoleSelectionRecord(
            capability: .tts,
            instanceId: UUID(),
            resourceID: "en-US",
            paramsJSON: Data(),
            updatedAt: .now
        )

        let capabilityEntries: [Capability: CapabilityStore.State.Entry] = [
            .stt: .init(selection: sttSelection, provider: nil, providers: [], installables: []),
            .tts: .init(selection: ttsSelection, provider: nil, providers: [], installables: [])
        ]

        let whisperClient = WhisperTranscriberClient.test(
            startRecording: { eventsStream.stream },
            stopRecording: {},
            reset: { didReset.withValue { $0 += 1 } }
        )

        let store = TestStore(initialState: ChatAudioFeature.State()) {
            ChatAudioFeature()
        } withDependencies: {
            $0.setupAggregator = setupAggregator
            $0.capabilitySessions = capabilitySessions
            $0.whisperTranscriber = whisperClient
            $0.capabilityStoreDependency = .mock(entries: capabilityEntries)
        }

        await store.send(.onAppear) {
            $0.isObserving = true
        }
        let sessionState = makeSessionState(
            phase: .connected,
            providerKind: .whisper,
            inventory: [.sttModel(id: "whisper-small", displayName: nil, isDefault: true)]
        )
        let snapshot = makeSnapshot(session: sessionState, resource: .ok)
        snapshotStream.continuation.yield(snapshot)
        sessionStream.continuation.yield(sessionState)
        await store.receive(.setupSnapshotUpdated(snapshot)) {
            $0.sttSnapshot = snapshot
        }
        await store.receive(.sttSessionUpdated(sessionState)) {
            $0.sessionState = sessionState
        }

        await store.send(.recordButtonTapped) {
            $0.isRecording = true
            $0.mode = .recording
        }

        await store.receive(._preparedModel("whisper-small")) {
            $0.lastModelID = "whisper-small"
        }
        await store.receive(._permissionStatusChanged(.granted)) {
            $0.permissionStatus = .granted
        }
        await store.send(.cancelTapped) {
            $0.isRecording = false
            $0.mode = .idle
            $0.transcript = ""
        }
        XCTAssertEqual(didReset.get(), 1)

        await store.send(.onDisappear) {
            $0.isObserving = false
        }
        snapshotStream.continuation.finish()
        sessionStream.continuation.finish()
        eventsStream.continuation.finish()
    }
}

// MARK: - Helpers

private func makeSnapshot(
    session: SessionState,
    resource: SetupAggregator.ChannelStatus
) -> SetupAggregator.Snapshot {
    SetupAggregator.Snapshot(
        channels: [
            .stt: .init(kind: .stt, session: session, resource: resource, params: .notApplicable)
        ]
    )
}

private func makeSessionState(
    phase: SessionPhase,
    providerKind: ProviderKind,
    inventory: [CapabilityInventoryItem]
) -> SessionState {
    SessionState(
        capability: .stt,
        provider: ProviderSnapshot(
            id: UUID(),
            capability: .stt,
            kind: providerKind,
            label: "Whisper",
            baseURL: "",
            authKind: .none,
            keychainRef: "",
            credentials: nil
        ),
        phase: phase,
        failure: nil,
        inventory: inventory
    )
}
