import ComposableArchitecture
import Foundation
import Logging
#if os(iOS)
import AVFoundation
#endif

actor ChatAudioRuntimeStateOwner {
    private var state = ChatAudioRuntime.EngineState()
    private var featureObservationGeneration: UInt64?
    private var nextFeatureObservationGeneration: UInt64 = 0

    enum RecordIntentReservation: Sendable {
        case queuedRestart
        case ignored
        case reserved(ChatAudioRuntime.EngineState)
    }

    func snapshot() -> ChatAudioRuntime.EngineState {
        state
    }

    func replace(with newState: ChatAudioRuntime.EngineState) {
        state = newState
    }

    func mergeSeededAppearState(_ seeded: ChatAudioRuntime.EngineState) -> ChatAudioRuntime.EngineState {
        // `seeded` has already been reconciled against the live STT/session state on appear.
        // Do not resurrect stale runtime phase from a previous feature lifetime.
        state = seeded
        return seeded
    }

    func reset() {
        state = .init()
        featureObservationGeneration = nil
    }

    func beginFeatureObservation() -> UInt64 {
        nextFeatureObservationGeneration &+= 1
        let generation = nextFeatureObservationGeneration
        featureObservationGeneration = generation
        return generation
    }

    func endFeatureObservation(ifMatches generation: UInt64) {
        guard featureObservationGeneration == generation else { return }
        featureObservationGeneration = nil
    }

    func reserveRecordIntentStart() -> RecordIntentReservation {
        if state.phase.isStopping {
            state.restartRequested = true
            return .queuedRestart
        }
        guard state.phase.isBusy == false else { return .ignored }
        guard state.phase.hasActiveRecording == false else { return .ignored }
        state.phase = .starting
        return .reserved(state)
    }
}

actor ChatAudioRuntimeObservationOwner {
    private var task: Task<Void, Never>?
    private var generation: UInt64?

    func replace(with newTask: Task<Void, Never>?, generation newGeneration: UInt64) {
        let previousTask = task
        task = newTask
        generation = newGeneration
        previousTask?.cancel()
    }

    func cancel() {
        let previousTask = task
        task = nil
        generation = nil
        previousTask?.cancel()
    }

    func cancel(ifMatches expectedGeneration: UInt64) {
        guard generation == expectedGeneration else { return }
        cancel()
    }

    func hasTask(for expectedGeneration: UInt64) -> Bool {
        task != nil && generation == expectedGeneration
    }
}

struct ChatAudioRuntime: Sendable {
    struct EngineState: Sendable {
        enum StopReason: Equatable, Sendable {
            case user
            case restart
        }

        enum Phase: Equatable, Sendable {
            case idle
            case starting
            case recording
            case stopping(StopReason)
            case failed(message: String)

            var hasActiveRecording: Bool {
                switch self {
                case .idle:
                    return false
                case .starting, .recording, .stopping:
                    return true
                case .failed:
                    return false
                }
            }

            var lifecycle: ChatAudioFeature.State.Lifecycle {
                switch self {
                case .idle:
                    return .idle
                case .starting:
                    return .starting
                case .recording:
                    return .recording
                case .stopping:
                    return .stopping
                case let .failed(message):
                    return .failed(message: message)
                }
            }

            var isStopping: Bool {
                if case .stopping = self { return true }
                return false
            }

            var isStarting: Bool {
                if case .starting = self { return true }
                return false
            }

            var isBusy: Bool {
                isStarting || isStopping
            }

            var supportsReconnectDrivenRestart: Bool {
                switch self {
                case .starting, .recording:
                    return true
                case .idle, .stopping, .failed:
                    return false
                }
            }
        }

        var phase: Phase = .idle
        var microphoneStatus: ChatAudioFeature.State.MicrophoneStatus = .ok
        var restartRequested = false
        var awaitingStopCompletion = false
        var isSuppressed = false
        var sttSnapshot = SetupAggregator.Snapshot(channels: [:])
        var sessionState: SessionState?
        var languageCode: String? = AppSettingsFeature.defaultLanguageCode()
        var activeConversationID: UUID?

        var viewState: ChatAudioFeature.RuntimeViewState {
            .init(
                hasActiveRecording: phase.hasActiveRecording,
                microphoneStatus: microphoneStatus,
                lifecycle: phase.lifecycle
            )
        }

        mutating func seed(from viewState: ChatAudioFeature.RuntimeViewState) {
            microphoneStatus = viewState.microphoneStatus
            phase = .from(viewState)
        }

        mutating func seed(from seedState: ChatAudioFeature.RuntimeSeedState) {
            seed(from: seedState.viewState)
            activeConversationID = seedState.activeConversationID
            isSuppressed = seedState.isSuppressed
        }
    }

    final class Ownership: @unchecked Sendable {
        let stateOwner = ChatAudioRuntimeStateOwner()
        let transcriptionObservationOwner = ChatAudioRuntimeObservationOwner()
    }

    let audioInputAvailability: AudioInputAvailabilityClient
    let capabilitySessions: CapabilitySessionsClient
    let defaults: DefaultsClient
    let logger: Logger
    let ownership: Ownership
    let setupAggregator: SetupAggregatorClient
}

extension ChatAudioRuntime {
    typealias Action = ChatAudioFeature.Action
    typealias CancelID = ChatAudioFeature.CancelID
    typealias RuntimeViewState = ChatAudioFeature.RuntimeViewState
    typealias Send = ComposableArchitecture.Send<Action>

    enum RestartPlan: Sendable {
        case queueOnly
        case stopThenRestart
        case startImmediately
    }

    enum StartPlan: Sendable {
        case start(languageCode: String?, modelID: String)
        case fail(message: String)
    }

    func observeFeatureRuntime(seedState: ChatAudioFeature.RuntimeSeedState) -> Effect<Action> {
        .run { [audioInputAvailability, capabilitySessions, defaults, setupAggregator] send in
            let observationGeneration = await ownership.stateOwner.beginFeatureObservation()
            defer {
                Task {
                    await ownership.stateOwner.endFeatureObservation(ifMatches: observationGeneration)
                    await ownership.transcriptionObservationOwner.cancel(ifMatches: observationGeneration)
                }
            }

            var initialEngine = await ownership.stateOwner.snapshot()
            initialEngine.seed(from: seedState)
            initialEngine.restartRequested = false
            initialEngine.awaitingStopCompletion = false
            initialEngine.sttSnapshot = await setupAggregator.current()
            initialEngine.sessionState = await capabilitySessions.current(.stt)
            initialEngine.languageCode = defaults.getString(.languageCode) ?? AppSettingsFeature.defaultLanguageCode()
            await reconcileOnAppear(&initialEngine)
            _ = await ownership.stateOwner.mergeSeededAppearState(initialEngine)
            await updateInputSuppressionInternal(isSuppressedByTts: initialEngine.isSuppressed)
            await reconcileVisibleSessionTranscriptionObservation(
                sessionState: initialEngine.sessionState,
                observationGeneration: observationGeneration,
                send: send
            )
            await Task.yield()
            let visibleEngine = await ownership.stateOwner.snapshot()
            await send(.runtimeViewStateUpdated(visibleEngine.viewState))

            await withTaskGroup(of: Void.self) { group in
                group.addTask {
                    let stream = await setupAggregator.subscribe()
                    for await snapshot in stream {
                        guard Task.isCancelled == false else { break }
                        await handleObservedSetupSnapshot(snapshot, send: send)
                    }
                }

                group.addTask {
                    let stream = defaults.observeString(.languageCode)
                    for await value in stream {
                        guard Task.isCancelled == false else { break }
                        await handleObservedLanguageCode(value?.nonEmpty, send: send)
                    }
                }

                group.addTask {
                    let stream = audioInputAvailability.observe()
                    for await event in stream {
                        guard Task.isCancelled == false else { break }
                        await handleObservedAudioInput(event, send: send)
                    }
                }

                group.addTask {
                    let stream = capabilitySessions.observe(.stt, replayCurrent: true)
                    for await session in stream {
                        guard Task.isCancelled == false else { break }
                        await handleObservedSessionState(session, send: send)
                        await reconcileVisibleSessionTranscriptionObservation(
                            sessionState: session,
                            observationGeneration: observationGeneration,
                            send: send
                        )
                    }
                }

                while Task.isCancelled == false {
                    do {
                        try await Task.sleep(nanoseconds: 1_000_000_000)
                    } catch {
                        break
                    }
                }
                group.cancelAll()
                await group.waitForAll()
            }
        }
        .cancellable(id: CancelID.observation, cancelInFlight: true)
    }

    func handleFeatureDisappear() -> Effect<Action> {
        .merge(
            .cancel(id: CancelID.observation),
            .cancel(id: CancelID.startRecording),
            .cancel(id: CancelID.inputSuppression),
            .run { send in
                var engine = await ownership.stateOwner.snapshot()
                engine.restartRequested = false
                guard engine.phase.hasActiveRecording else {
                    await ownership.stateOwner.replace(with: engine)
                    await runAudioSessionActivation(false)
                    return
                }

                engine.phase = .stopping(.user)
                engine.awaitingStopCompletion = true
                await replace(engine, send: send)
                await stopRecording(send: send)
            }
        )
    }

    func handleRecordIntent() -> Effect<Action> {
        .run { send in
            switch await ownership.stateOwner.reserveRecordIntentStart() {
            case .queuedRestart, .ignored:
                return

            case let .reserved(engine):
                await send(.runtimeViewStateUpdated(engine.viewState))
                await beginStart(using: engine, send: send, reservePhase: false)
            }
        }
        .cancellable(id: CancelID.startRecording)
    }

    func handleStopIntent() -> Effect<Action> {
        .merge(
            .cancel(id: CancelID.startRecording),
            .run { send in
                var engine = await ownership.stateOwner.snapshot()
                guard engine.phase.hasActiveRecording else { return }
                guard engine.phase.isStopping == false else { return }
                engine.restartRequested = false
                engine.phase = .stopping(.user)
                engine.awaitingStopCompletion = true
                await replace(engine, send: send)
                await stopRecording(send: send)
            }
        )
    }

    func handleDismissError() -> Effect<Action> {
        .run { send in
            var engine = await ownership.stateOwner.snapshot()
            guard case .failed = engine.phase else { return }
            engine.phase = .idle
            await replace(engine, send: send)
        }
    }

    func handleActiveConversationChanged(_ conversationID: UUID?) -> Effect<Action> {
        .run { send in
            await updateConfiguration(send: send) { engine in
                engine.activeConversationID = conversationID
            }
        }
    }

    func handlePauseForPlayback() -> Effect<Action> {
        .run { _ in
            var engine = await ownership.stateOwner.snapshot()
            guard engine.isSuppressed == false else { return }
            engine.isSuppressed = true
            await ownership.stateOwner.replace(with: engine)
            await updateInputSuppressionInternal(isSuppressedByTts: true)
        }
        .cancellable(id: CancelID.inputSuppression, cancelInFlight: true)
    }

    func handleResumeForPlayback() -> Effect<Action> {
        .run { _ in
            var engine = await ownership.stateOwner.snapshot()
            guard engine.isSuppressed else { return }
            engine.isSuppressed = false
            await ownership.stateOwner.replace(with: engine)
            do {
                try await Task.sleep(nanoseconds: 200_000_000)
            } catch {
                return
            }
            await updateInputSuppressionInternal(isSuppressedByTts: false)
        }
        .cancellable(id: CancelID.inputSuppression, cancelInFlight: true)
    }

    private func beginStart(
        using engine: EngineState,
        send: Send,
        reservePhase: Bool = true
    ) async {
        let refreshedSnapshot = await setupAggregator.current()
        let refreshedSessionState = await capabilitySessions.current(.stt)
        let refreshedLanguageCode = defaults.getString(.languageCode) ?? AppSettingsFeature.defaultLanguageCode()
        guard Task.isCancelled == false else { return }

        var preparedEngine = await ownership.stateOwner.snapshot()
        preparedEngine.sttSnapshot = refreshedSnapshot
        preparedEngine.sessionState = refreshedSessionState
        preparedEngine.languageCode = refreshedLanguageCode
        guard Task.isCancelled == false else { return }
        guard preparedEngine.phase.isStopping == false else { return }

        if reservePhase, preparedEngine.phase == .idle {
            preparedEngine.phase = .starting
            await replace(preparedEngine, send: send)
        } else {
            await ownership.stateOwner.replace(with: preparedEngine)
        }

        switch startPlan(for: preparedEngine) {
        case let .fail(message):
            var next = preparedEngine
            next.restartRequested = false
            next.phase = .failed(message: message)
            await replace(next, send: send)
            await runAudioSessionActivation(false)

        case .start:
            var next = preparedEngine
            if reservePhase {
                next.phase = .starting
                await replace(next, send: send)
            }
            await prewarmTtsForAudioInteraction()
            guard Task.isCancelled == false else { return }
            await runAudioSessionActivation(true)
            guard Task.isCancelled == false else { return }
            let currentSetupSnapshot = await setupAggregator.current()
            let currentSessionState = await capabilitySessions.current(.stt)
            let currentLanguageCode = defaults.getString(.languageCode) ?? AppSettingsFeature.defaultLanguageCode()
            let currentEngine = await ownership.stateOwner.snapshot()
            var refreshedEngine = currentEngine
            refreshedEngine.sttSnapshot = currentSetupSnapshot
            refreshedEngine.sessionState = currentSessionState
            refreshedEngine.languageCode = currentLanguageCode
            guard refreshedEngine.phase == .starting else {
                await runAudioSessionActivation(false)
                return
            }
            switch startPlan(for: refreshedEngine) {
            case let .fail(message):
                var next = refreshedEngine
                next.restartRequested = false
                next.phase = .failed(message: message)
                await replace(next, send: send)
                await runAudioSessionActivation(false)

            case let .start(refreshedLanguageCode, refreshedModelID):
                await ownership.stateOwner.replace(with: refreshedEngine)
                await startRecording(
                    languageCode: refreshedLanguageCode,
                    modelID: refreshedModelID,
                    send: send
                )
            }
        }
    }

    private func startRecording(languageCode: String?, modelID: String, send: Send) async {
        do {
            let params = STTParams()
            logger.debug(
                "Starting STT transcription",
                metadata: [
                    "modelID": .string(modelID),
                    "language": .string(languageCode ?? "nil")
                ]
            )
            try await capabilitySessions.withSttSession { session, _ in
                try await session.startTranscribe(
                    SttTranscriptionRequest(
                        modelID: modelID,
                        params: params,
                        languageCode: languageCode
                    )
                )
            }
            var engine = await ownership.stateOwner.snapshot()
            if engine.phase == .recording {
                return
            }
            guard engine.phase == .starting else {
                do {
                    try await capabilitySessions.withSttSession { session, _ in
                        await session.endTranscribe()
                    }
                } catch {
                    logger.debug(
                        "Skipped stale STT start cleanup without live session",
                        metadata: ["error": .string(String(describing: error))]
                    )
                }
                await runAudioSessionActivation(false)
                return
            }
            if engine.restartRequested {
                engine.phase = .stopping(.restart)
                engine.awaitingStopCompletion = true
                await replace(engine, send: send)
                await stopRecording(send: send)
            }
        } catch is CancellationError {
            logger.info("Cancelled audio recording")
        } catch {
            let appError = AppError.from(error)
            let current = await ownership.stateOwner.snapshot()
            guard current.phase == .starting else {
                return
            }
            await handleStartRecordingFailure(appError, send: send)
        }
    }

    private func stopRecording(send: Send) async {
        do {
            try await capabilitySessions.withSttSession { session, _ in
                await session.endTranscribe()
            }
        } catch {
            logger.debug(
                "STT stop completed without live session",
                metadata: ["error": .string(String(describing: error))]
            )
        }
        await handleStopCompleted(send: send)
    }

    private func handleStopCompleted(send: Send) async {
        var engine = await ownership.stateOwner.snapshot()
        guard case .stopping = engine.phase else { return }
        engine.awaitingStopCompletion = false
        engine.phase = .idle
        await replace(engine, send: send)
        let shouldRestartImmediately = engine.restartRequested
        if shouldRestartImmediately {
            await consumeQueuedRestartIfPossible(send: send)
            return
        }
        await runAudioSessionActivation(false)
    }

    private func handleObservedSetupSnapshot(_ snapshot: SetupAggregator.Snapshot, send: Send) async {
        await updateConfiguration(send: send) { engine in
            engine.sttSnapshot = snapshot
        }
    }

    private func handleObservedSessionState(_ sessionState: SessionState, send: Send) async {
        await updateConfiguration(send: send) { engine in
            engine.sessionState = sessionState
        }
    }

    private func handleObservedLanguageCode(_ languageCode: String?, send: Send) async {
        await updateConfiguration(send: send) { engine in
            engine.languageCode = languageCode ?? AppSettingsFeature.defaultLanguageCode()
        }
    }

    private func handleObservedAudioInput(_ event: AudioInputAvailability, send: Send) async {
        var engine = await ownership.stateOwner.snapshot()
        switch event {
        case .available:
            let shouldRestartForReconnect =
                engine.microphoneStatus.isDisconnected
                && engine.phase.supportsReconnectDrivenRestart
            engine.microphoneStatus = .ok
            await replace(engine, send: send)
            await updateInputSuppressionInternal(isSuppressedByTts: engine.isSuppressed)
            if shouldRestartForReconnect {
                await requestRestart(send: send)
            }

        case .unavailable:
            engine.microphoneStatus = .disconnected(
                message: "Microphone not available. Please enable a microphone."
            )
            await replace(engine, send: send)
            await updateInputSuppressionInternal(isSuppressedByTts: engine.isSuppressed)
        }
    }

    private func handleObservedTranscriptionEvent(_ event: TranscriptionEvent, send: Send) async {
        switch event {
        case .started:
            await handleObservedTranscriptionStarted(send: send)

        case let .transcriptedSegments(snapshot):
            guard await transitionToRecordingIfNeeded(send: send) else { return }
            let rawMessage = snapshot.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard rawMessage.isEmpty == false else { return }
            let message = TranscriptFilter
                .redactedText(rawMessage)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard message.isEmpty == false else { return }
            guard TranscriptFilter.shouldDrop(message) == false else {
                logger.info(
                    "Transcript dropped by filter",
                    metadata: [
                        "length": .string("\(message.count)"),
                        "preview": .string(String(message.prefix(48)))
                    ]
                )
                return
            }
            await send(.runtimeTranscriptReady(message))

        case .finished:
            await handleObservedTranscriptionFinished(send: send)

        case let .error(error):
            await handleObservedTranscriptionFailure(error, send: send, shouldNotifyReducer: true)
        }
    }

    private func handleObservedTranscriptionStarted(send: Send) async {
        guard await transitionToRecordingIfNeeded(send: send) else { return }
    }

    private func transitionToRecordingIfNeeded(send: Send) async -> Bool {
        var engine = await ownership.stateOwner.snapshot()
        if engine.phase == .recording {
            return true
        }
        guard engine.phase == .starting else {
            return false
        }
        if engine.restartRequested {
            engine.phase = .stopping(.restart)
            await replace(engine, send: send)
            await stopRecording(send: send)
            return false
        }
        engine.phase = .recording
        await replace(engine, send: send)
        return true
    }

    private func handleObservedTranscriptionFinished(send: Send) async {
        var engine = await ownership.stateOwner.snapshot()
        guard engine.phase.hasActiveRecording else { return }
        if case .stopping = engine.phase {
            guard engine.awaitingStopCompletion == false else { return }
        }
        engine.awaitingStopCompletion = false
        engine.phase = .idle
        await replace(engine, send: send)
        await runAudioSessionActivation(false)
        await consumeQueuedRestartIfPossible(send: send)
    }

    private func handleObservedTranscriptionFailure(
        _ error: AppError,
        send: Send,
        shouldNotifyReducer: Bool
    ) async {
        var engine = await ownership.stateOwner.snapshot()
        guard engine.phase.hasActiveRecording else { return }
        let modelID = engine.sttChannel?.resourceID
        if engine.restartRequested, engine.microphoneStatus == .ok {
            engine.awaitingStopCompletion = false
            engine.phase = .idle
            await replace(engine, send: send)
            await runAudioSessionActivation(false)
            await consumeQueuedRestartIfPossible(send: send)
            return
        }

        if case .stopping(.user) = engine.phase {
            engine.awaitingStopCompletion = false
            engine.phase = .idle
            await replace(engine, send: send)
            await runAudioSessionActivation(false)
            return
        }

        engine.restartRequested = false
        engine.awaitingStopCompletion = false
        engine.phase = .failed(message: error.userFacingMessage)
        await replace(engine, send: send)
        await runAudioSessionActivation(false)
        if shouldNotifyReducer {
            await send(.runtimeRecordingError(error, modelID: modelID))
        }
    }

    private func handleStartRecordingFailure(
        _ error: AppError,
        send: Send
    ) async {
        var engine = await ownership.stateOwner.snapshot()
        guard engine.phase == .starting else { return }
        if engine.restartRequested, engine.microphoneStatus == .ok {
            engine.awaitingStopCompletion = false
            engine.phase = .idle
            await replace(engine, send: send)
            await runAudioSessionActivation(false)
            await consumeQueuedRestartIfPossible(send: send)
            return
        }
        let modelID = engine.sttChannel?.resourceID
        engine.restartRequested = false
        engine.awaitingStopCompletion = false
        engine.phase = .failed(message: error.userFacingMessage)
        await replace(engine, send: send)
        await runAudioSessionActivation(false)
        await send(.runtimeRecordingError(error, modelID: modelID))
    }

    private func updateConfiguration(
        send: Send,
        mutation: (inout EngineState) -> Void
    ) async {
        var engine = await ownership.stateOwner.snapshot()
        let previousKey = engine.recordingKey
        mutation(&engine)
        let newKey = engine.recordingKey
        await ownership.stateOwner.replace(with: engine)

        guard previousKey != newKey else { return }
        if case .stopping(.user) = engine.phase {
            return
        }
        if newKey == nil {
            await stopForInvalidConfiguration(send: send)
            return
        }
        await requestRestart(send: send)
    }

    private func stopForInvalidConfiguration(send: Send) async {
        var engine = await ownership.stateOwner.snapshot()
        guard engine.phase.hasActiveRecording else { return }
        engine.restartRequested = false
        guard engine.phase.isStopping == false else {
            await ownership.stateOwner.replace(with: engine)
            return
        }
        engine.phase = .stopping(.user)
        engine.awaitingStopCompletion = true
        await replace(engine, send: send)
        await stopRecording(send: send)
    }

    private func requestRestart(send: Send) async {
        var engine = await ownership.stateOwner.snapshot()
        switch restartPlan(for: engine) {
        case .queueOnly:
            engine.restartRequested = true
            await ownership.stateOwner.replace(with: engine)

        case .stopThenRestart:
            engine.restartRequested = true
            engine.phase = .stopping(.restart)
            engine.awaitingStopCompletion = true
            await replace(engine, send: send)
            await stopRecording(send: send)

        case .startImmediately:
            engine.restartRequested = false
            await ownership.stateOwner.replace(with: engine)
            await beginStart(using: engine, send: send)
        }
    }

    private func consumeQueuedRestartIfPossible(send: Send) async {
        var engine = await ownership.stateOwner.snapshot()
        guard engine.restartRequested else { return }
        guard engine.phase.hasActiveRecording == false else { return }
        guard engine.phase == .idle else { return }
        engine.restartRequested = false
        await ownership.stateOwner.replace(with: engine)
        await beginStart(using: engine, send: send)
    }

    private func replace(_ engine: EngineState, send: Send) async {
        await ownership.stateOwner.replace(with: engine)
        await send(.runtimeViewStateUpdated(engine.viewState))
    }

    private func attachTranscriptionObservation(
        events: AsyncStream<TranscriptionEvent>,
        observationGeneration: UInt64,
        send: Send
    ) async {
        actor ReadyBox {
            private var continuation: CheckedContinuation<Void, Never>?

            func install(_ continuation: CheckedContinuation<Void, Never>) {
                self.continuation = continuation
            }

            func resume() {
                continuation?.resume()
                continuation = nil
            }
        }

        let readyBox = ReadyBox()
        let task = Task {
            await readyBox.resume()
            for await event in events {
                guard Task.isCancelled == false else { break }
                await handleObservedTranscriptionEvent(event, send: send)
            }
        }
        await ownership.transcriptionObservationOwner.replace(
            with: task,
            generation: observationGeneration
        )
        await withCheckedContinuation { continuation in
            Task {
                await readyBox.install(continuation)
                await readyBox.resume()
            }
        }
    }

    private func reconcileVisibleSessionTranscriptionObservation(
        sessionState: SessionState?,
        observationGeneration: UInt64,
        send: Send
    ) async {
        guard let sessionState, sessionState.phase == .connected else {
            await ownership.transcriptionObservationOwner.cancel(ifMatches: observationGeneration)
            return
        }
        guard await ownership.transcriptionObservationOwner.hasTask(for: observationGeneration) == false else {
            return
        }
        do {
            try await capabilitySessions.withSttSession { session, _ in
                let events = await session.transcriptionEvents()
                await attachTranscriptionObservation(
                    events: events,
                    observationGeneration: observationGeneration,
                    send: send
                )
            }
        } catch {
            await ownership.transcriptionObservationOwner.cancel(ifMatches: observationGeneration)
        }
    }

    private func reconcileOnAppear(_ engine: inout EngineState) async {
        actor LiveTranscriptionStateBox {
            private(set) var value: SttSession.TranscriptionState?

            func set(_ newValue: SttSession.TranscriptionState) {
                value = newValue
            }
        }

        guard let sessionState = engine.sessionState else { return }
        guard sessionState.phase == .connected else {
            if engine.phase.hasActiveRecording {
                engine.awaitingStopCompletion = false
                engine.phase = .idle
            }
            return
        }

        let liveStateBox = LiveTranscriptionStateBox()
        do {
            try await capabilitySessions.withSttSession { session, _ in
                await liveStateBox.set(await session.transcriptionState())
            }
        } catch {
            return
        }
        let liveState = await liveStateBox.value

        guard let liveState else { return }
        switch liveState {
        case .idle:
            if engine.phase != .idle {
                engine.awaitingStopCompletion = false
                engine.phase = .idle
            }
        case .starting:
            engine.awaitingStopCompletion = false
            engine.phase = .starting
        case .recording:
            engine.awaitingStopCompletion = false
            engine.phase = .recording
        case .stopping:
            engine.awaitingStopCompletion = false
            if case let .stopping(reason) = engine.phase {
                engine.phase = .stopping(reason)
            } else {
                engine.phase = .stopping(.user)
            }
        }
    }

    private func prewarmTtsForAudioInteraction() async {
        await capabilitySessions.prewarmTtsForAudioInteraction()
    }

    private func updateInputSuppressionInternal(isSuppressedByTts: Bool) async {
        do {
            try await capabilitySessions.withSttSession { session, _ in
                await session.setInputSuppressed(isSuppressedByTts)
            }
        } catch {
            logger.debug(
                "Input suppression skipped",
                metadata: ["error": .string(String(describing: error))]
            )
        }
    }

    private func restartPlan(for engine: EngineState) -> RestartPlan {
        if engine.phase.isBusy || engine.phase.isStopping {
            return .queueOnly
        }
        if engine.phase.hasActiveRecording {
            return .stopThenRestart
        }
        return .startImmediately
    }

    private func startPlan(for engine: EngineState) -> StartPlan {
        if engine.hasSetupIssue {
            return .fail(message: engine.setupIssueMessage ?? "Configure speech recognition in Setup.")
        }
        guard let sessionState = engine.sessionState else {
            return .fail(message: "Speech session unavailable.")
        }
        guard sessionState.phase == .connected else {
            return .fail(message: "Speech session is not connected.")
        }
        guard sessionState.provider?.kind == .whisper else {
            return .fail(message: "Unsupported STT provider.")
        }
        guard let modelID = engine.sttChannel?.resourceID.nonEmpty else {
            return .fail(message: "Configure speech recognition in Setup.")
        }
        return .start(languageCode: engine.languageCode?.nonEmpty, modelID: modelID)
    }

    func setAudioSessionActive(_ shouldActivate: Bool) -> Effect<Action> {
        #if os(iOS)
            return .run { _ in
                await runAudioSessionActivation(shouldActivate)
            }
        #else
            .none
        #endif
    }

    func runAudioSessionActivation(_ shouldActivate: Bool) async {
        #if os(iOS)
            await MainActor.run {
                let session = AVAudioSession.sharedInstance()
                do {
                    if shouldActivate {
                        try session.setCategory(
                            .playAndRecord,
                            mode: .voiceChat,
                            options: [
                                .defaultToSpeaker,
                                .allowBluetoothHFP,
                                .allowBluetoothA2DP,
                                .duckOthers
                            ]
                        )
                        try session.setActive(true, options: .notifyOthersOnDeactivation)
                    } else {
                        try session.setActive(false, options: .notifyOthersOnDeactivation)
                    }
                } catch {
                    logger.error(
                        "Audio session update failed",
                        metadata: ["error": .string(String(describing: error))]
                    )
                }
            }
        #else
            _ = shouldActivate
        #endif
    }

}

private extension ChatAudioRuntime.EngineState {
    static let setupLoadingMessage = "Speech setup is still loading."

    func statusCountsAsIssue(_ status: SetupAggregator.ChannelStatus) -> Bool {
        switch status {
        case .missing, .unavailable, .languageMismatch:
            return true
        case .notApplicable, .ok:
            return false
        }
    }

    var sttChannel: SetupAggregator.CapabilityChannels? {
        sttSnapshot.channels[.stt]
    }

    var ttsChannel: SetupAggregator.CapabilityChannels? {
        sttSnapshot.channels[.tts]
    }

    var hasSttSetupIssue: Bool {
        guard let channel = sttChannel else { return true }
        return statusCountsAsIssue(channel.resource) || statusCountsAsIssue(channel.params)
    }

    var hasTtsSetupIssue: Bool {
        guard let channel = ttsChannel else { return true }
        return statusCountsAsIssue(channel.resource) || statusCountsAsIssue(channel.params)
    }

    var hasSetupIssue: Bool {
        hasSttSetupIssue || hasTtsSetupIssue
    }

    var setupIssueMessage: String? {
        guard sttChannel != nil, ttsChannel != nil else {
            return Self.setupLoadingMessage
        }
        return sttChannel?.issueMessage ?? ttsChannel?.issueMessage
    }

    struct RecordingKey: Equatable, Sendable {
        var sttChannel: SetupAggregator.CapabilityChannels?
        var languageCode: String?
        var conversationID: UUID?
    }

    var recordingKey: RecordingKey? {
        guard phase.hasActiveRecording else { return nil }
        guard hasSetupIssue == false else { return nil }
        guard
            let sessionState,
            sessionState.phase == .connected,
            sessionState.provider?.kind == .whisper
        else {
            return nil
        }
        return RecordingKey(
            sttChannel: sttChannel,
            languageCode: languageCode?.nonEmpty,
            conversationID: activeConversationID
        )
    }
}

private extension ChatAudioRuntime.EngineState.Phase {
    static func from(_ viewState: ChatAudioFeature.RuntimeViewState) -> Self {
        switch viewState.lifecycle {
        case .idle:
            return .idle
        case .starting:
            return .starting
        case .recording:
            return .recording
        case .stopping:
            return .stopping(.user)
        case let .failed(message):
            return .failed(message: message)
        }
    }
}
