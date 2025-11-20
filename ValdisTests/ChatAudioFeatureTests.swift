import ComposableArchitecture
import Dependencies
import Foundation
import XCTest
@testable import Valdis

@MainActor
final class ChatAudioFeatureTests: XCTestCase {
    func testRecordHappyPathAutoSend() async throws {
        let snapshotStream = AsyncStream<SetupAggregator.Snapshot>.makeStream()
        let sessionStream = AsyncStream<SessionState>.makeStream()
        let aggregatorStartCount = LockedValue(0)
        let aggregatorStopCount = LockedValue(0)
        let clock = TestClock()
        let sttHarness = ChatAudioSttSessionHarness()
        let latestSessionState = LockIsolated<SessionState?>(nil)
        let firstTranscriptionID = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
        let secondTranscriptionID = UUID(uuidString: "00000000-0000-0000-0000-000000000002")!
        let uuidValues = LockIsolated([firstTranscriptionID, secondTranscriptionID])

        let setupAggregator = SetupAggregatorClient.test(
            start: { aggregatorStartCount.withValue { $0 += 1 } },
            stop: { aggregatorStopCount.withValue { $0 += 1 } },
            subscribe: { snapshotStream.stream },
            current: { SetupAggregator.Snapshot(channels: [:]) }
        )

        var capabilitySessions = CapabilitySessionsClient.noop
        capabilitySessions.observeStream = { capability, _ in
            XCTAssertEqual(capability, .stt)
            return sessionStream.stream
        }
        capabilitySessions.withSttSession = { body in
            guard let sessionState = latestSessionState.value else {
                throw CapabilitySessionRegistryError.capabilityNotConfigured(.stt)
            }
            try await body(sttHarness.session, sessionState)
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
        let store = TestStore(initialState: ChatAudioFeature.State()) {
            ChatAudioFeature()
        } withDependencies: {
            $0.setupAggregator = setupAggregator
            $0.capabilitySessions = capabilitySessions
            $0.capabilityStoreDependency = .mock(entries: capabilityEntries)
            $0.continuousClock = clock
            $0.uuid = IdGenerator { uuidValues.withValue { $0.removeFirst() } }
        }

        await store.send(.onAppear) {
            $0.isObserving = true
        }
        XCTAssertEqual(aggregatorStartCount.get(), 1)

        let sessionState = makeSessionState(
            phase: .connected,
            providerKind: .whisper,
            inventory: [CapabilityInventoryItem.sttModel(id: "whisper-medium", displayName: nil, isDefault: true)]
        )
        let snapshot = makeSnapshot(session: sessionState, resource: .ok)
        snapshotStream.continuation.yield(snapshot)
        sessionStream.continuation.yield(sessionState)
        latestSessionState.setValue(sessionState)

        await store.receive(.setupSnapshotUpdated(snapshot)) {
            $0.sttSnapshot = snapshot
        }
        await store.receive(.sttSessionUpdated(sessionState)) {
            $0.sessionState = sessionState
        }

        await store.send(.recordButtonTapped()) {
            $0.mode = .recording
            $0.isRecording = true
            $0.transcript.isFinal = false
            $0.isPreparing = true
            $0.activeTranscriptionID = firstTranscriptionID
        }

        let transcriptionID = try XCTUnwrap(store.state.activeTranscriptionID)

        await store.receive(._activeSelectionUpdated("whisper-medium")) {
            $0.activeSelectionID = "whisper-medium"
        }

        await store.receive(._preparedModel("whisper-medium")) {
            $0.lastModelID = "whisper-medium"
        }
        sttHarness.emit(.partial(partial), transcriptionID: transcriptionID)
        await store.receive(.transcriptionEvent(.partial(partial))) {
            $0.permissionStatus = .granted
            $0.transcript.text = "hel"
            $0.transcript.isFinal = false
            $0.isPreparing = false
            $0.isPermissionPromptPresented = false
        }

        await clock.advance(by: .seconds(1))

        await store.receive(.autoCommitFired) {
            $0.pendingAutoCommit = true
            $0.shouldResumeRecordingAfterAutoCommit = true
            $0.shouldKeepRecordingModeOnCommit = true
            $0.activeTranscriptionID = nil
        }

        sttHarness.emit(.final(final), transcriptionID: transcriptionID)
        await store.receive(.transcriptionEvent(.final(final))) {
            $0.transcript.text = "hello world"
            $0.transcript.isFinal = true
            $0.pendingAutoCommit = false
            $0.isPreparing = false
            $0.isPermissionPromptPresented = false
            $0.activeTranscriptionID = nil
        }

        await store.receive(.commitTranscript) {
            $0.mode = .recording
            $0.transcript.text = ""
            $0.transcript.isFinal = false
            $0.shouldKeepRecordingModeOnCommit = false
        }

        await store.receive(.delegate(.sendMessage("hello world")))

        var restartedTranscriptionID: UUID?
        sttHarness.emitFinished(transcriptionID: transcriptionID)
        await store.receive(.transcriptionEvent(.finished)) {
            $0.shouldResumeRecordingAfterAutoCommit = false
            $0.isPreparing = false
            $0.activeTranscriptionID = secondTranscriptionID
            restartedTranscriptionID = $0.activeTranscriptionID
        }
        let restartID = try XCTUnwrap(restartedTranscriptionID)
        await store.receive(._activeSelectionUpdated("whisper-medium"))
        await store.receive(._preparedModel("whisper-medium"))
        XCTAssertEqual(store.state.activeTranscriptionID, restartID)

        let started = await sttHarness.startedRequests.count
        XCTAssertEqual(started, 2)

        await store.send(.onDisappear) {
            $0.mode = .idle
            $0.isObserving = false
            $0.error = nil
            $0.transcript.text = ""
            $0.transcript.isFinal = false
            $0.isRecording = false
            $0.pendingAutoCommit = false
            $0.shouldResumeRecordingAfterAutoCommit = false
            $0.shouldKeepRecordingModeOnCommit = false
            $0.pendingConfigRestart = false
            $0.activeSelectionID = nil
            $0.isPreparing = false
            $0.activeTranscriptionID = nil
        }
        XCTAssertEqual(aggregatorStopCount.get(), 1)

        snapshotStream.continuation.finish()
        sessionStream.continuation.finish()
    }

    func testAutoStartTriggeredWhenAudioModeReady() async throws {
        let conversationID = UUID()
        let sessionStream = AsyncStream<SessionState>.makeStream()
        let sttHarness = ChatAudioSttSessionHarness()
        let latestSessionState = LockIsolated<SessionState?>(nil)
        let transcriptionID = UUID(uuidString: "00000000-0000-0000-0000-000000000021")!
        let uuidValues = LockIsolated([transcriptionID])
        let sttSelection = RoleSelectionRecord(
            capability: .stt,
            instanceId: UUID(),
            resourceID: "whisper-medium",
            paramsJSON: Data(),
            updatedAt: .now
        )
        let capabilityEntries: [Capability: CapabilityStore.State.Entry] = [
            .stt: .init(selection: sttSelection, provider: nil, providers: [], installables: []),
            .tts: .init(selection: nil, provider: nil, providers: [], installables: [])
        ]
        var capabilitySessions = CapabilitySessionsClient.noop
        capabilitySessions.observeStream = { capability, _ in
            XCTAssertEqual(capability, .stt)
            return sessionStream.stream
        }
        capabilitySessions.withSttSession = { body in
            guard let sessionState = latestSessionState.value else {
                throw CapabilitySessionRegistryError.capabilityNotConfigured(.stt)
            }
            try await body(sttHarness.session, sessionState)
        }
        let store = TestStore(initialState: ChatAudioFeature.State()) {
            ChatAudioFeature()
        } withDependencies: {
            $0.setupAggregator = SetupAggregatorClient.test()
            $0.capabilitySessions = capabilitySessions
            $0.capabilityStoreDependency = .mock(entries: capabilityEntries)
            $0.uuid = IdGenerator { uuidValues.withValue { $0.removeFirst() } }
        }

        let sessionState = makeSessionState(
            phase: .connected,
            providerKind: .whisper,
            inventory: [
                .sttModel(id: "whisper-medium", displayName: nil, isDefault: true)
            ]
        )
        let snapshot = makeSnapshot(session: sessionState, resource: .ok)
        latestSessionState.setValue(sessionState)
        sessionStream.continuation.yield(sessionState)

        await store.send(.activeConversationChanged(conversationID)) {
            $0.activeConversationId = conversationID
        }
        await store.send(.interactionModeChanged(.audio)) {
            $0.interaction = .audio
        }
        await store.send(.sttSessionUpdated(sessionState)) {
            $0.sessionState = sessionState
        }
        await store.send(.setupSnapshotUpdated(snapshot)) {
            $0.sttSnapshot = snapshot
        }

        await store.receive(.recordButtonTapped(isAutoStart: true)) {
            $0.mode = .recording
            $0.isRecording = true
            $0.transcript.text = ""
            $0.transcript.segments = []
            $0.transcript.isFinal = false
            $0.transcript.shouldAutoSend = true
            $0.pendingAutoCommit = false
            $0.shouldResumeRecordingAfterAutoCommit = false
            $0.shouldKeepRecordingModeOnCommit = false
            $0.pendingConfigRestart = false
            $0.activeSelectionID = nil
            $0.isPreparing = true
            $0.autoStart.isAutoStarting = true
            $0.activeTranscriptionID = transcriptionID
        }

        await store.receive(._activeSelectionUpdated("whisper-medium")) {
            $0.activeSelectionID = "whisper-medium"
        }
        await store.receive(._preparedModel("whisper-medium")) {
            $0.lastModelID = "whisper-medium"
        }
        let startedRequests = await sttHarness.startedRequests
        XCTAssertEqual(startedRequests.first?.transcriptionID, transcriptionID)
        sttHarness.emitFinished(transcriptionID: transcriptionID)
        await store.receive(.transcriptionEvent(.finished)) {
            $0.autoStart.isAutoStarting = false
            $0.isPreparing = false
            $0.isRecording = false
            $0.mode = .idle
            $0.activeTranscriptionID = nil
        }
    }

    func testAutoStartPermissionDenialTriggersFallback() async {
        var initialState = ChatAudioFeature.State()
        initialState.autoStart.isAutoStarting = true
        initialState.isRecording = true
        initialState.mode = .recording
        initialState.interaction = .audio

        let store = TestStore(initialState: initialState) {
            ChatAudioFeature()
        }

        await store.send(.transcriptionEvent(.error("Microphone access is required for transcription."))) {
            $0.isRecording = false
            $0.mode = .idle
            $0.transcript.shouldAutoSend = false
            $0.error = "Microphone access is required for transcription."
            $0.transcript.isFinal = false
            $0.isPreparing = false
            $0.pendingAutoCommit = false
            $0.shouldResumeRecordingAfterAutoCommit = false
            $0.shouldKeepRecordingModeOnCommit = false
            $0.pendingConfigRestart = false
            $0.activeSelectionID = nil
            $0.activeTranscriptionID = nil
            $0.permissionStatus = .denied
            $0.isPermissionPromptPresented = true
            $0.autoStart.isAutoStarting = false
            $0.autoStart.failureCount = 0
            $0.autoStart.fallback = .init(
                message: "Голосовой ввод отключён: разрешите доступ к микрофону в настройках.",
                cta: .openSettings
            )
            $0.autoStart.pendingInteractionFallback = .text
            $0.interaction = .text
        }
    }

    func testAutoStartRepeatedFailureTriggersFallbackAfterThreshold() async {
        var initialState = ChatAudioFeature.State()
        initialState.autoStart.isAutoStarting = true
        initialState.isRecording = true
        initialState.mode = .recording
        initialState.autoStart.failureCount = 1
        initialState.interaction = .audio

        let store = TestStore(initialState: initialState) {
            ChatAudioFeature()
        }

        await store.send(.transcriptionEvent(.error("Failed to start"))) {
            $0.isRecording = false
            $0.mode = .idle
            $0.transcript.shouldAutoSend = false
            $0.error = "Failed to start"
            $0.transcript.isFinal = false
            $0.isPreparing = false
            $0.isPermissionPromptPresented = false
            $0.pendingAutoCommit = false
            $0.shouldResumeRecordingAfterAutoCommit = false
            $0.shouldKeepRecordingModeOnCommit = false
            $0.pendingConfigRestart = false
            $0.activeSelectionID = nil
            $0.autoStart.failureCount = 0
            $0.autoStart.fallback = .init(
                message: "Не удалось автоматически включить микрофон. Продолжайте в текстовом режиме и попробуйте позже.",
                cta: .retryAudio
            )
            $0.autoStart.pendingInteractionFallback = .text
            $0.interaction = .text
            $0.autoStart.isAutoStarting = false
        }
    }

    func testFinalSnapshotCommitsAndRestartsWithoutTimer() async throws {
        let snapshotStream = AsyncStream<SetupAggregator.Snapshot>.makeStream()
        let sessionStream = AsyncStream<SessionState>.makeStream()
        let clock = TestClock()
        let sttHarness = ChatAudioSttSessionHarness()
        let latestSessionState = LockIsolated<SessionState?>(nil)
        let firstTranscriptionID = UUID(uuidString: "00000000-0000-0000-0000-000000000011")!
        let secondTranscriptionID = UUID(uuidString: "00000000-0000-0000-0000-000000000012")!
        let uuidValues = LockIsolated([firstTranscriptionID, secondTranscriptionID])

        let setupAggregator = SetupAggregatorClient.test(
            start: {},
            stop: {},
            subscribe: { snapshotStream.stream },
            current: { SetupAggregator.Snapshot(channels: [:]) }
        )
        var capabilitySessions = CapabilitySessionsClient.noop
        capabilitySessions.observeStream = { capability, _ in
            XCTAssertEqual(capability, .stt)
            return sessionStream.stream
        }
        capabilitySessions.withSttSession = { body in
            guard let sessionState = latestSessionState.value else {
                throw CapabilitySessionRegistryError.capabilityNotConfigured(.stt)
            }
            try await body(sttHarness.session, sessionState)
        }

        let sttSelection = RoleSelectionRecord(
            capability: .stt,
            instanceId: UUID(),
            resourceID: "whisper-medium",
            paramsJSON: Data(),
            updatedAt: .now
        )

        let capabilityEntries: [Capability: CapabilityStore.State.Entry] = [
            .stt: .init(selection: sttSelection, provider: nil, providers: [], installables: []),
            .tts: .init(selection: nil, provider: nil, providers: [], installables: [])
        ]

        let partial = TranscriptionEvent.Snapshot(text: "hel", segments: [], languageCode: "en")
        let final = TranscriptionEvent.Snapshot(text: "hello world", segments: [], languageCode: "en")

        let store = TestStore(initialState: ChatAudioFeature.State()) {
            ChatAudioFeature()
        } withDependencies: {
            $0.setupAggregator = setupAggregator
            $0.capabilitySessions = capabilitySessions
            $0.capabilityStoreDependency = .mock(entries: capabilityEntries)
            $0.continuousClock = clock
            $0.uuid = IdGenerator { uuidValues.withValue { $0.removeFirst() } }
        }

        await store.send(.onAppear) {
            $0.isObserving = true
        }

        let sessionState = makeSessionState(
            phase: .connected,
            providerKind: .whisper,
            inventory: [.sttModel(id: "whisper-medium", displayName: nil, isDefault: true)]
        )
        let snapshot = makeSnapshot(session: sessionState, resource: .ok)
        latestSessionState.setValue(sessionState)
        snapshotStream.continuation.yield(snapshot)
        sessionStream.continuation.yield(sessionState)

        await store.receive(.setupSnapshotUpdated(snapshot)) {
            $0.sttSnapshot = snapshot
        }
        await store.receive(.sttSessionUpdated(sessionState)) {
            $0.sessionState = sessionState
        }

        await store.send(.recordButtonTapped()) {
            $0.isRecording = true
            $0.mode = .recording
            $0.isPreparing = true
            $0.activeTranscriptionID = firstTranscriptionID
        }

        XCTAssertEqual(store.state.activeTranscriptionID, firstTranscriptionID)

        await store.receive(._activeSelectionUpdated("whisper-medium")) {
            $0.activeSelectionID = "whisper-medium"
        }
        await store.receive(._preparedModel("whisper-medium")) {
            $0.lastModelID = "whisper-medium"
        }

        sttHarness.emit(.partial(partial), transcriptionID: firstTranscriptionID)
        await store.receive(.transcriptionEvent(.partial(partial))) {
            $0.transcript.text = "hel"
            $0.transcript.isFinal = false
            $0.permissionStatus = .granted
            $0.isPreparing = false
            $0.isPermissionPromptPresented = false
        }

        sttHarness.emit(.final(final), transcriptionID: firstTranscriptionID)
        await store.receive(.transcriptionEvent(.final(final))) {
            $0.transcript.text = "hello world"
            $0.transcript.isFinal = true
            $0.shouldKeepRecordingModeOnCommit = true
            $0.shouldResumeRecordingAfterAutoCommit = true
            $0.permissionStatus = .granted
            $0.isPreparing = false
            $0.isPermissionPromptPresented = false
            $0.activeTranscriptionID = nil
        }
        await store.receive(.commitTranscript) {
            $0.transcript.text = ""
            $0.transcript.isFinal = false
            $0.shouldKeepRecordingModeOnCommit = false
        }
        await store.receive(.delegate(.sendMessage("hello world")))

        sttHarness.emitFinished(transcriptionID: firstTranscriptionID)
        await store.receive(.transcriptionEvent(.finished)) {
            $0.shouldResumeRecordingAfterAutoCommit = false
            $0.isPreparing = false
            $0.activeTranscriptionID = secondTranscriptionID
        }
        await store.receive(._activeSelectionUpdated("whisper-medium"))
        await store.receive(._preparedModel("whisper-medium"))
        XCTAssertEqual(store.state.activeTranscriptionID, secondTranscriptionID)

        let started = await sttHarness.startedRequests.count
        XCTAssertEqual(started, 2)

        await store.send(.onDisappear) {
            $0.isObserving = false
            $0.activeSelectionID = nil
            $0.isRecording = false
            $0.mode = .idle
            $0.activeTranscriptionID = nil
        }
        let ended = await sttHarness.endedTranscriptions.count
        XCTAssertEqual(ended, 2)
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

        await store.send(.recordButtonTapped()) {
            $0.error = "Model not selected"
            $0.mode = .idle
            $0.transcript.isFinal = false
        }

        await store.send(.onDisappear) {
            $0.isObserving = false
            $0.error = nil
            $0.transcript.text = ""
            $0.transcript.isFinal = false
            $0.pendingConfigRestart = false
            $0.activeSelectionID = nil
        }
        snapshotStream.continuation.finish()
        sessionStream.continuation.finish()
    }

    func testCancelResetsStateAndResetsClient() async throws {
        let snapshotStream = AsyncStream<SetupAggregator.Snapshot>.makeStream()
        let sessionStream = AsyncStream<SessionState>.makeStream()
        let sttHarness = ChatAudioSttSessionHarness()
        let latestSessionState = LockIsolated<SessionState?>(nil)
        let transcriptionID = UUID(uuidString: "00000000-0000-0000-0000-000000000031")!
        let uuidValues = LockIsolated([transcriptionID])

        let setupAggregator = SetupAggregatorClient.test(
            start: {},
            stop: {},
            subscribe: { snapshotStream.stream },
            current: { SetupAggregator.Snapshot(channels: [:]) }
        )

        var capabilitySessions = CapabilitySessionsClient.noop
        capabilitySessions.observeStream = { capability, _ in
            XCTAssertEqual(capability, .stt)
            return sessionStream.stream
        }
        capabilitySessions.withSttSession = { body in
            guard let sessionState = latestSessionState.value else {
                throw CapabilitySessionRegistryError.capabilityNotConfigured(.stt)
            }
            try await body(sttHarness.session, sessionState)
        }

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

        let store = TestStore(initialState: ChatAudioFeature.State()) {
            ChatAudioFeature()
        } withDependencies: {
            $0.setupAggregator = setupAggregator
            $0.capabilitySessions = capabilitySessions
            $0.capabilityStoreDependency = .mock(entries: capabilityEntries)
            $0.uuid = IdGenerator { uuidValues.withValue { $0.removeFirst() } }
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
        latestSessionState.setValue(sessionState)
        snapshotStream.continuation.yield(snapshot)
        sessionStream.continuation.yield(sessionState)
        await store.receive(.setupSnapshotUpdated(snapshot)) {
            $0.sttSnapshot = snapshot
        }
        await store.receive(.sttSessionUpdated(sessionState)) {
            $0.sessionState = sessionState
        }

        await store.send(.recordButtonTapped()) {
            $0.isRecording = true
            $0.mode = .recording
            $0.transcript.isFinal = false
            $0.isPreparing = true
            $0.activeTranscriptionID = transcriptionID
        }

        XCTAssertEqual(store.state.activeTranscriptionID, transcriptionID)

        await store.receive(._activeSelectionUpdated("whisper-small")) {
            $0.activeSelectionID = "whisper-small"
        }

        await store.receive(._preparedModel("whisper-small")) {
            $0.lastModelID = "whisper-small"
        }
        await store.send(.cancelTapped) {
            $0.isRecording = false
            $0.mode = .idle
            $0.transcript.text = ""
            $0.transcript.isFinal = false
            $0.pendingConfigRestart = false
            $0.activeSelectionID = nil
            $0.isPreparing = false
            $0.activeTranscriptionID = nil
        }
        let ended = await sttHarness.endedTranscriptions
        XCTAssertEqual(ended, [transcriptionID])

        await store.send(.onDisappear) {
            $0.isObserving = false
            $0.transcript.text = ""
            $0.transcript.isFinal = false
            $0.pendingConfigRestart = false
            $0.activeSelectionID = nil
            $0.isPreparing = false
            $0.activeTranscriptionID = nil
        }
        snapshotStream.continuation.finish()
        sessionStream.continuation.finish()
    }

    func testPermissionDeniedShowsPromptAndOpensSettings() async throws {
        let snapshotStream = AsyncStream<SetupAggregator.Snapshot>.makeStream()
        let sessionStream = AsyncStream<SessionState>.makeStream()
        let openCount = LockedValue(0)
        let sttHarness = ChatAudioSttSessionHarness()
        let latestSessionState = LockIsolated<SessionState?>(nil)
        let transcriptionID = UUID(uuidString: "00000000-0000-0000-0000-000000000041")!
        let uuidValues = LockIsolated([transcriptionID])

        let setupAggregator = SetupAggregatorClient.test(
            start: {},
            stop: {},
            subscribe: { snapshotStream.stream },
            current: { SetupAggregator.Snapshot(channels: [:]) }
        )
        var capabilitySessions = CapabilitySessionsClient.noop
        capabilitySessions.observeStream = { capability, _ in
            XCTAssertEqual(capability, .stt)
            return sessionStream.stream
        }
        capabilitySessions.withSttSession = { body in
            guard let sessionState = latestSessionState.value else {
                throw CapabilitySessionRegistryError.capabilityNotConfigured(.stt)
            }
            try await body(sttHarness.session, sessionState)
        }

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

        let store = TestStore(initialState: ChatAudioFeature.State()) {
            ChatAudioFeature()
        } withDependencies: {
            $0.setupAggregator = setupAggregator
            $0.capabilitySessions = capabilitySessions
            $0.capabilityStoreDependency = .mock(entries: capabilityEntries)
            $0.appSettingsOpener = .init(open: { openCount.withValue { $0 += 1 } })
            $0.uuid = IdGenerator { uuidValues.withValue { $0.removeFirst() } }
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
        latestSessionState.setValue(sessionState)
        snapshotStream.continuation.yield(snapshot)
        sessionStream.continuation.yield(sessionState)
        await store.receive(.setupSnapshotUpdated(snapshot)) {
            $0.sttSnapshot = snapshot
        }
        await store.receive(.sttSessionUpdated(sessionState)) {
            $0.sessionState = sessionState
        }

        await store.send(.recordButtonTapped()) {
            $0.isRecording = true
            $0.mode = .recording
            $0.transcript.isFinal = false
            $0.isPreparing = true
            $0.activeTranscriptionID = transcriptionID
        }

        await store.receive(._activeSelectionUpdated("whisper-small")) {
            $0.activeSelectionID = "whisper-small"
        }

        await store.receive(._preparedModel("whisper-small")) {
            $0.lastModelID = "whisper-small"
        }

        XCTAssertEqual(store.state.activeTranscriptionID, transcriptionID)
        sttHarness.emitError("Microphone access is required for transcription.", transcriptionID: transcriptionID)
        await store.receive(.transcriptionEvent(.error("Microphone access is required for transcription."))) {
            $0.isRecording = false
            $0.mode = .idle
            $0.transcript.shouldAutoSend = false
            $0.error = "Microphone access is required for transcription."
            $0.transcript.isFinal = false
            $0.isPreparing = false
            $0.pendingAutoCommit = false
            $0.shouldResumeRecordingAfterAutoCommit = false
            $0.shouldKeepRecordingModeOnCommit = false
            $0.pendingConfigRestart = false
            $0.activeSelectionID = nil
            $0.activeTranscriptionID = nil
            $0.permissionStatus = .denied
            $0.isPermissionPromptPresented = true
        }

        await store.send(.openSettingsButtonTapped) {
            $0.isPermissionPromptPresented = false
        }
        XCTAssertEqual(openCount.get(), 1)

        await store.send(.onDisappear) {
            $0.isObserving = false
            $0.transcript.text = ""
            $0.transcript.isFinal = false
            $0.isPermissionPromptPresented = false
            $0.error = nil
            $0.pendingConfigRestart = false
            $0.activeSelectionID = nil
            $0.isPreparing = false
            $0.activeTranscriptionID = nil
        }
        snapshotStream.continuation.finish()
        sessionStream.continuation.finish()
    }

    func testSessionDisconnectStopsRecording() async throws {
        let snapshotStream = AsyncStream<SetupAggregator.Snapshot>.makeStream()
        let sessionStream = AsyncStream<SessionState>.makeStream()
        let sttHarness = ChatAudioSttSessionHarness()
        let latestSessionState = LockIsolated<SessionState?>(nil)
        let transcriptionID = UUID(uuidString: "00000000-0000-0000-0000-000000000051")!
        let uuidValues = LockIsolated([transcriptionID])

        let setupAggregator = SetupAggregatorClient.test(
            start: {},
            stop: {},
            subscribe: { snapshotStream.stream },
            current: { SetupAggregator.Snapshot(channels: [:]) }
        )

        var capabilitySessions = CapabilitySessionsClient.noop
        capabilitySessions.observeStream = { capability, _ in
            XCTAssertEqual(capability, .stt)
            return sessionStream.stream
        }
        capabilitySessions.withSttSession = { body in
            guard let sessionState = latestSessionState.value else {
                throw CapabilitySessionRegistryError.capabilityNotConfigured(.stt)
            }
            try await body(sttHarness.session, sessionState)
        }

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

        let store = TestStore(initialState: ChatAudioFeature.State()) {
            ChatAudioFeature()
        } withDependencies: {
            $0.setupAggregator = setupAggregator
            $0.capabilitySessions = capabilitySessions
            $0.capabilityStoreDependency = .mock(entries: capabilityEntries)
            $0.uuid = IdGenerator { uuidValues.withValue { $0.removeFirst() } }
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
        latestSessionState.setValue(sessionState)
        snapshotStream.continuation.yield(snapshot)
        sessionStream.continuation.yield(sessionState)
        await store.receive(.setupSnapshotUpdated(snapshot)) {
            $0.sttSnapshot = snapshot
        }
        await store.receive(.sttSessionUpdated(sessionState)) {
            $0.sessionState = sessionState
        }

        await store.send(.recordButtonTapped()) {
            $0.isRecording = true
            $0.mode = .recording
            $0.transcript.isFinal = false
            $0.isPreparing = true
            $0.activeTranscriptionID = transcriptionID
        }

        XCTAssertEqual(store.state.activeTranscriptionID, transcriptionID)

        await store.receive(._activeSelectionUpdated("whisper-small")) {
            $0.activeSelectionID = "whisper-small"
        }

        await store.receive(._preparedModel("whisper-small")) {
            $0.lastModelID = "whisper-small"
        }

        let disconnectingState = makeSessionState(
            phase: .connecting,
            providerKind: .whisper,
            inventory: [.sttModel(id: "whisper-small", displayName: nil, isDefault: true)]
        )
        latestSessionState.setValue(disconnectingState)
        sessionStream.continuation.yield(disconnectingState)
        await store.receive(.sttSessionUpdated(disconnectingState)) {
            $0.sessionState = disconnectingState
            $0.isRecording = false
            $0.mode = .idle
            $0.transcript.text = ""
            $0.transcript.segments = []
            $0.error = nil
            $0.transcript.shouldAutoSend = true
            $0.transcript.isFinal = false
            $0.pendingAutoCommit = false
            $0.shouldResumeRecordingAfterAutoCommit = false
            $0.shouldKeepRecordingModeOnCommit = false
            $0.pendingConfigRestart = false
            $0.activeSelectionID = nil
            $0.isPreparing = false
            $0.activeTranscriptionID = nil
        }
        let ended = await sttHarness.endedTranscriptions
        XCTAssertEqual(ended, [transcriptionID])

        await store.send(.onDisappear) {
            $0.isObserving = false
            $0.mode = .idle
            $0.transcript.text = ""
            $0.transcript.isFinal = false
            $0.pendingConfigRestart = false
            $0.activeSelectionID = nil
            $0.isPreparing = false
            $0.activeTranscriptionID = nil
        }

        snapshotStream.continuation.finish()
        sessionStream.continuation.finish()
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

private extension ChatAudioFeature.State {
    var pendingAutoCommit: Bool {
        get { autoCommit.isPending }
        set { autoCommit.isPending = newValue }
    }

    var shouldResumeRecordingAfterAutoCommit: Bool {
        get { autoCommit.shouldResumeRecording }
        set { autoCommit.shouldResumeRecording = newValue }
    }

    var shouldKeepRecordingModeOnCommit: Bool {
        get { autoCommit.shouldKeepRecordingMode }
        set { autoCommit.shouldKeepRecordingMode = newValue }
    }
}

// MARK: - STT harness

private final class ChatAudioSttSessionHarness: @unchecked Sendable {
    let capability = ChatAudioTestSttCapability()
    let session: SttSession

    init(policy: SessionPolicy = SessionPolicy(eventBufferLimit: 4)) {
        let snapshot = ProviderSnapshot(
            id: UUID(),
            capability: .stt,
            kind: .whisper,
            label: "Whisper",
            baseURL: ""
        )
        self.session = SttSession(
            snapshot: snapshot,
            capability: capability,
            policy: policy
        )
    }

    func emit(
        _ event: TranscriptionEvent,
        transcriptionID: UUID
    ) {
        capability.send(
            .transcription(
                SttTranscriptionStreamEvent(
                    transcriptionID: transcriptionID,
                    event: event
                )
            )
        )
    }

    func emitFinished(transcriptionID: UUID) {
        emit(.finished, transcriptionID: transcriptionID)
    }

    func emitError(
        _ message: String,
        transcriptionID: UUID
    ) {
        emit(.error(message), transcriptionID: transcriptionID)
    }

    var startedRequests: [SttTranscriptionRequest] {
        get async { await capability.startedRequests }
    }

    var endedTranscriptions: [UUID] {
        get async { await capability.endedTranscriptions }
    }
}

private final class ChatAudioTestSttCapability: SttCapability, @unchecked Sendable {
    var modelProvisioning: ModelProvisioning? { nil }

    private let stream: AsyncStream<SttSessionEvent>
    private let continuation: AsyncStream<SttSessionEvent>.Continuation

    private actor State {
        var listModelRequests: [SttModelListRequest] = []
        var startedRequests: [SttTranscriptionRequest] = []
        var endedTranscriptions: [UUID] = []

        func recordListRequest(_ r: SttModelListRequest) { listModelRequests.append(r) }
        func recordStart(_ r: SttTranscriptionRequest) { startedRequests.append(r) }
        func recordEnd(_ id: UUID) { endedTranscriptions.append(id) }

        func snapshot() -> (
            list: [SttModelListRequest],
            started: [SttTranscriptionRequest],
            ended: [UUID]
        ) {
            (listModelRequests, startedRequests, endedTranscriptions)
        }
    }

    private let state = State()

    init() {
        let pair = AsyncStream<SttSessionEvent>.makeStream(bufferingPolicy: .unbounded)
        stream = pair.stream
        continuation = pair.continuation
        continuation.yield(.connected)
    }

    func listModels(_ request: SttModelListRequest) async throws {
        await state.recordListRequest(request)
    }

    func startTranscribe(_ request: SttTranscriptionRequest) async throws {
        await state.recordStart(request)
    }

    func endTranscribe(transcriptionID: UUID) async throws {
        await state.recordEnd(transcriptionID)
    }

    func events() -> AsyncStream<SttSessionEvent> {
        stream
    }

    func send(_ event: SttSessionEvent) {
        continuation.yield(event)
    }

    var startedRequests: [SttTranscriptionRequest] {
        get async { (await state.snapshot()).started }
    }

    var endedTranscriptions: [UUID] {
        get async { (await state.snapshot()).ended }
    }
}
