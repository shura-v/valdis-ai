import ComposableArchitecture
import Foundation
import Logging
#if os(iOS)
    import UIKit
#endif

@Reducer
struct ChatRootFeature {
    @ObservableState
    struct State: Equatable {
        #if os(iOS)
            var initialIdleTimerDisabled: Bool?
        #endif
        var list = ChatListFeature.State()
        var conversation = ChatConversationFeature.State()
        var session = SessionCoordinator.State()
        var realtimeObserver = RealtimeObserverFeature.State()
        var sessionState: SessionState?
        var audio = ChatAudioFeature.State()
        var speech = ChatSpeechFeature.State()
        var attachmentIntake = AttachmentIntakeFeature.State()
        var surface: ChatSurface = .messages
        var isAvatarSurfaceActive = false
        var wasStreaming = false
        init(
            list: ChatListFeature.State = .init(),
            conversation: ChatConversationFeature.State = .init(),
            session: SessionCoordinator.State = .init(),
            realtimeObserver: RealtimeObserverFeature.State = .init(),
            sessionState: SessionState? = nil,
            audio: ChatAudioFeature.State = .init(),
            speech: ChatSpeechFeature.State = .init(),
            attachmentIntake: AttachmentIntakeFeature.State = .init(),
            surface: ChatSurface = .messages,
            isAvatarSurfaceActive: Bool = false,
            wasStreaming: Bool = false
        ) {
            self.list = list
            self.conversation = conversation
            self.session = session
            self.realtimeObserver = realtimeObserver
            self.sessionState = sessionState
            self.audio = audio
            self.speech = speech
            self.attachmentIntake = attachmentIntake
            self.surface = surface
            self.isAvatarSurfaceActive = isAvatarSurfaceActive
            self.wasStreaming = wasStreaming
        }
    }

    @CasePathable
    enum Action: Equatable {
        case onAppear
        case onDisappear
        case list(ChatListFeature.Action)
        case conversation(ChatConversationFeature.Action)
        case session(SessionCoordinator.Action)
        case realtimeObserver(RealtimeObserverFeature.Action)
        case _historyPipelineEvent(HistoryPipelineEvent)
        case sessionStateUpdated(SessionState)
        case audio(ChatAudioFeature.Action)
        case speech(ChatSpeechFeature.Action)
        case attachmentIntake(AttachmentIntakeFeature.Action)
        case conversationObservationUpdated(ConversationSnapshot?)
        case setSurface(ChatSurface)
        case autoPlayLatestAssistant(UUID)
        case _setIdleTimerBaseline(Bool)
        case stopInferenceTapped
        case togglePauseTapped
        case micToggleTapped
    }

    @Dependency(\.chatSettings) internal var chatSettings
    @Dependency(\.historyPipeline) internal var historyPipeline
    @Dependency(\.capabilitySessions) internal var capabilitySessions
    @Dependency(\.capabilityEvents) internal var capabilityEvents
    @Dependency(\.messages) internal var messages
    @Dependency(\.conversations) internal var conversations
    private let sttDeafDuringPlaybackEnabled = true


    var body: some ReducerOf<Self> {
        Scope(state: \.audio, action: \.audio) {
            ChatAudioFeature()
        }
        Reduce { state, action in
            switch action {
            case .onAppear:
                return .merge(
                    .send(.list(.onAppear)),
                    .run { [chatSettings] send in
                        let activeConversationId = await MainActor.run {
                            chatSettings.activeConversationId()
                        }
                        await send(.conversation(.setActiveConversation(activeConversationId)))
                    },
                    .send(.audio(.onAppear)),
                    .run { [chatSettings] send in
                        let isAvatarSurfaceActive = await MainActor.run {
                            chatSettings.isAvatarSurfaceActive()
                        }
                        let surface: ChatSurface = isAvatarSurfaceActive ? .avatar : .messages
                        await send(.setSurface(surface))
                    },
                    .send(.session(.bootstrap(conversationID: nil))),
                    .send(.realtimeObserver(.start)),
                    .send(.speech(.onAppear)),
                    historyPipelineEffect(),
                    sessionStateObservationEffect(),
                    ttsSelectionObservationEffect(),
                    captureIdleTimerBaseline()
                )

            case .onDisappear:
                Self.logger.info("Stopping playback on disappear")
                return .merge(
                    .send(.session(.detach)),
                    .send(.realtimeObserver(.stop)),
                    .send(.audio(.stopTapped)),
                    .send(.speech(.stop)),
                    .send(.speech(.onDisappear)),
                    .send(.audio(.onDisappear)),
                    .cancel(id: CancelID.conversationObservation),
                    .cancel(id: CancelID.historyPipeline),
                    .cancel(id: CancelID.sessionState),
                    .cancel(id: CancelID.ttsSelection),
                    restoreIdleTimer(state: state)
                )

            case .conversation(.requestHistory(shouldFlush: _)):
                return .send(
                    .session(
                        .bootstrap(conversationID: state.conversation.activeConversationId)
                    )
                )

            case .conversation(.sessionEvent):
                return .none

            case let .conversation(.setActiveConversation(conversationID)):
                let previousConversationID = state.conversation.activeConversationId
                if previousConversationID != conversationID {
                    Self.logger.info(
                        "Stopping playback on conversation change",
                        metadata: [
                            "fromConversationId": .string(previousConversationID?.uuidString ?? "nil"),
                            "toConversationId": .string(conversationID?.uuidString ?? "nil")
                        ]
                    )
                }
                let stopEffect: Effect<Action> = previousConversationID == conversationID
                    ? .none
                    : .merge(
                        .send(.speech(.stop)),
                        .send(.audio(.stopTapped))
                    )
                state.wasStreaming = false
                return .merge(
                    .send(.session(.conversationChanged(conversationID))),
                    stopEffect,
                    observeConversation(conversationID)
                )
            case let .conversation(.delegate(.activeConversationCreated(conversationID))):
                let previousConversationID = state.conversation.activeConversationId
                if previousConversationID != conversationID {
                    Self.logger.info(
                        "Stopping playback on new conversation",
                        metadata: [
                            "fromConversationId": .string(previousConversationID?.uuidString ?? "nil"),
                            "toConversationId": .string(conversationID.uuidString)
                        ]
                    )
                }
                state.wasStreaming = false
                return .merge(
                    .send(.speech(.stop)),
                    .send(.session(.conversationChanged(conversationID))),
                    observeConversation(conversationID)
                )

            case let .list(.deleteConfirmed(id)):
                guard state.conversation.activeConversationId == id else { return .none }
                return .send(.conversation(.setActiveConversation(nil)))

            case .conversation(._intakeCompleted):
                return .send(.attachmentIntake(.intakeCompleted))

            case let .attachmentIntake(.delegate(delegateAction)):
                switch delegateAction {
                case let .ingestGalleryItems(items, skippedCount):
                    return .send(.conversation(.ingestGalleryItems(items, skippedCount: skippedCount)))
                case let .ingestCameraCapture(item):
                    return .send(.conversation(.ingestCameraCapture(item)))
                case let .ingestFileURLs(urls):
                    return .send(.conversation(.ingestFileURLs(urls)))
                }

            case .list, .conversation:
                return .none

            case .session:
                return .none

            case .attachmentIntake:
                return .none

            case let .sessionStateUpdated(sessionState):
                state.sessionState = sessionState
                return .merge(
                    .send(.list(.sessionConnectivityChanged(sessionState))),
                    .send(.conversation(.sessionConnectivityChanged(sessionState)))
                )

            case let .realtimeObserver(.delegate(delegateAction)):
                switch delegateAction {
                case .didOpen:
                    return .send(.list(.transportReconnected))
                case .didClose:
                    return .send(.list(.transportDisconnected))
                case let .didReceiveEvent(envelope):
                    return handleRealtimeEvent(envelope)
                }

            case .realtimeObserver:
                return .none
            case let .conversationObservationUpdated(snapshot):
                guard let snapshot else {
                    state.wasStreaming = false
                    return .none
                }
                Self.logger.debug(
                    "Observed conversation snapshot",
                    metadata: [
                        "conversationId": .string(snapshot.id.uuidString),
                        "state": .string("\(snapshot.state)"),
                        "activeConversationId": .string(state.conversation.activeConversationId?.uuidString ?? "nil")
                    ]
                )
                guard let activeConversationId = state.conversation.activeConversationId,
                      activeConversationId == snapshot.id
                else {
                    state.wasStreaming = false
                    return .none
                }
                let effect = updateWasStreaming(
                    &state,
                    conversationID: snapshot.id,
                    newState: snapshot.state
                )
                let conversationEffect: Effect<Action> = .send(.conversation(.conversationSnapshotUpdated(snapshot)))
                return .merge(effect, conversationEffect)

            case let ._historyPipelineEvent(.syncRequested(resetState)):
                _ = resetState
                return .merge(
                    .send(.list(.reload)),
                    .send(.conversation(.requestHistory(shouldFlush: false)))
                )
            case ._historyPipelineEvent:
                return .none

            case let .audio(.delegate(.sendMessage(message))):
                return .merge(
                    .send(.conversation(.sendText(message))),
                    updateIdleTimer(state: state)
                )

            case let .audio(audioAction):
                let playbackEffect: Effect<Action>
                if sttDeafDuringPlaybackEnabled,
                   state.speech.status == .speaking,
                   state.audio.isSuppressed == false,
                   case .transcriptionEvent(.started) = audioAction {
                    playbackEffect = .send(.audio(.pauseForPlayback))
                } else {
                    playbackEffect = .none
                }
                return .merge(playbackEffect, updateIdleTimer(state: state))

            case let .speech(speechAction):
                let shouldMuteDuringPlayback = sttDeafDuringPlaybackEnabled
                let baseEffect: Effect<Action> = {
                    guard shouldMuteDuringPlayback else { return .none }
                    switch speechAction {
                    case .ttsEvent(.started):
                        guard state.audio.isSuppressed == false else { return .none }
                        return .send(.audio(.pauseForPlayback))
                    case .ttsEvent(.failed), .playbackFinished, .playbackFailed, .stop:
                        guard state.audio.isSuppressed else { return .none }
                        return .send(.audio(.resumeForPlayback))
                    default:
                        return .none
                    }
                }()
                return .merge(baseEffect, updateIdleTimer(state: state))

            case let .setSurface(interaction):
                let previousSurface = state.surface
                state.surface = interaction
                let isAvatarSurfaceActive = interaction == .avatar
                state.isAvatarSurfaceActive = isAvatarSurfaceActive
                var effects: [Effect<Action>] = [
                    .send(.conversation(.setPromptMode(promptMode(forChatSurface: isAvatarSurfaceActive)))),
                    updateIdleTimer(state: state)
                ]
                if previousSurface != interaction {
                    effects.append(.run { [chatSettings, isAvatarSurfaceActive] _ in
                        await chatSettings.setAvatarActive(isAvatarSurfaceActive)
                    })
                }
                return .merge(effects)

            case let .autoPlayLatestAssistant(conversationID):
                guard state.conversation.activeConversationId == conversationID else { return .none }
                return autoPlayLatestAssistantResponse(conversationID: conversationID, surface: state.surface)

            case let ._setIdleTimerBaseline(value):
                #if os(iOS)
                    if state.initialIdleTimerDisabled == nil {
                        state.initialIdleTimerDisabled = value
                    }
                #endif
                return updateIdleTimer(state: state)

            case .stopInferenceTapped:
                Self.logger.info("Stopping inference on stop button")
                return .merge(
                    .send(.conversation(.stopActiveInference)),
                    .send(.speech(.stop))
                )

            case .togglePauseTapped:
                guard state.speech.status == .speaking else { return .none }
                let isMuted = state.speech.isPlaybackPaused
                Self.logger.info(
                    isMuted ? "Resuming TTS playback" : "Pausing TTS playback",
                    metadata: ["synthesisId": .string(state.speech.activeSynthesisID?.uuidString ?? "nil")]
                )
                return .send(isMuted ? .speech(.resumePlayback) : .speech(.pausePlayback))

            case .micToggleTapped:
                let isRecording = state.audio.isRecording
                if isRecording {
                    return .send(.audio(.stopTapped))
                } else {
                    return .send(.audio(.recordButtonTapped))
                }
            }
        }

        Scope(state: \.list, action: \.list) {
            ChatListFeature()
        }
        Scope(state: \.conversation, action: \.conversation) {
            ChatConversationFeature()
        }
        Scope(state: \.attachmentIntake, action: \.attachmentIntake) {
            AttachmentIntakeFeature()
        }
        Scope(state: \.session, action: \.session) {
            SessionCoordinator()
        }
        Scope(state: \.speech, action: \.speech) {
            ChatSpeechFeature()
        }
        Scope(state: \.realtimeObserver, action: \.realtimeObserver) {
            RealtimeObserverFeature()
        }
    }
}

extension ChatRootFeature {
    static let logger = Logger(label: "Chat.RootFeature")

    func autoPlayLatestAssistantResponse(conversationID: UUID, surface: ChatSurface) -> Effect<Action> {
        .run { [messages] send in
            do {
                let latestMessages = try await messages.latestMessages(conversationID, 1)
                guard let latestMessage = latestMessages.last,
                      latestMessage.role == .assistant,
                      latestMessage.kind == .chat
                else { return }
                let trimmed = latestMessage.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard trimmed.isEmpty == false else { return }
                let key = PlaybackKey(
                    conversationID: conversationID,
                    surface: surface,
                    messageID: latestMessage.id,
                    text: trimmed
                )
                Self.logger.info(
                    "Autoplay prepared",
                    metadata: [
                        "conversationId": .string(conversationID.uuidString),
                        "messageId": .string(latestMessage.id.uuidString),
                        "surface": .string("\(surface)")
                    ]
                )
                await send(.speech(.setPlaybackKey(key)))
            } catch {
                Self.logger.warning(
                    "Failed to auto play assistant response",
                    metadata: [
                        "conversationId": .string(conversationID.uuidString),
                        "error": .string(String(describing: error))
                    ]
                )
            }
        }
    }
}

private extension ChatRootFeature {
    func handleStreamingFinished(conversationID: UUID, state: inout State) -> Effect<Action> {
        guard state.conversation.activeConversationId == conversationID else {
            Self.logger.debug(
                "Skipping autoplay for inactive conversation",
                metadata: [
                    "conversationId": .string(conversationID.uuidString),
                    "activeConversationId": .string(state.conversation.activeConversationId?.uuidString ?? "nil")
                ]
            )
            return .none
        }
        let shouldAutoPlay = state.isAvatarSurfaceActive
            || (state.surface == .messages && state.audio.isRecording)
        guard shouldAutoPlay else {
            Self.logger.info(
                "Autoplay skipped by guard",
                metadata: [
                    "conversationId": .string(conversationID.uuidString),
                    "surface": .string("\(state.surface)"),
                    "isRecording": .string("\(state.audio.isRecording)"),
                    "voiceEnabled": .string("\(state.isAvatarSurfaceActive)")
                ]
            )
            return .none
        }
        Self.logger.info(
            "Autoplay triggered",
            metadata: [
                "conversationId": .string(conversationID.uuidString),
                "surface": .string("\(state.surface)"),
                "isRecording": .string("\(state.audio.isRecording)"),
                "voiceEnabled": .string("\(state.isAvatarSurfaceActive)")
            ]
        )
        return .send(.autoPlayLatestAssistant(conversationID))
    }

    func updateWasStreaming(
        _ state: inout State,
        conversationID: UUID,
        newState: ConversationState
    ) -> Effect<Action> {
        guard state.conversation.activeConversationId == conversationID else { return .none }
        let wasStreaming = state.wasStreaming
        state.wasStreaming = newState == .streaming
        guard wasStreaming, newState == .idle else { return .none }
        Self.logger.info(
            "Streaming finished; evaluating autoplay",
            metadata: [
                "conversationId": .string(conversationID.uuidString),
                "surface": .string("\(state.surface)"),
                "isRecording": .string("\(state.audio.isRecording)"),
                "voiceEnabled": .string("\(state.isAvatarSurfaceActive)")
            ]
        )
        return handleStreamingFinished(conversationID: conversationID, state: &state)
    }

    func captureIdleTimerBaseline() -> Effect<Action> {
        #if os(iOS)
            .run { send in
                let value = await MainActor.run {
                    UIApplication.shared.isIdleTimerDisabled
                }
                await send(._setIdleTimerBaseline(value))
            }
        #else
            .none
        #endif
    }

    func restoreIdleTimer(state: State) -> Effect<Action> {
        #if os(iOS)
            guard let baseline = state.initialIdleTimerDisabled else { return .none }
            return .run { _ in
                await MainActor.run {
                    UIApplication.shared.isIdleTimerDisabled = baseline
                }
            }
        #else
            .none
        #endif
    }

    func updateIdleTimer(state: State) -> Effect<Action> {
        #if os(iOS)
            guard let baseline = state.initialIdleTimerDisabled else { return .none }
            let shouldKeepAwake = state.audio.isStarting
                || (state.isAvatarSurfaceActive && (state.audio.isRecording || state.speech.status != .idle))
            let target = shouldKeepAwake ? true : baseline
            return .run { _ in
                await MainActor.run {
                    UIApplication.shared.isIdleTimerDisabled = target
                }
            }
        #else
            .none
        #endif
    }
}

private func promptMode(forChatSurface isAvatarSurfaceActive: Bool) -> PromptMode {
    isAvatarSurfaceActive ? .voice : .text
}

extension ChatRootFeature {
    @Reducer
    struct SessionCoordinator {
        @ObservableState
        struct State: Equatable {
            var activeConversationID: UUID?
            var activeProvider: ProviderSnapshot?
            var conversationAuthority: ConversationAuthority?
            var isBootstrapping = false
            var lifecycleSteps: [SessionLifecycleStep] = []
            init(
                activeConversationID: UUID? = nil,
                activeProvider: ProviderSnapshot? = nil,
                conversationAuthority: ConversationAuthority? = nil,
                isBootstrapping: Bool = false,
                lifecycleSteps: [SessionLifecycleStep] = []
            ) {
                self.activeConversationID = activeConversationID
                self.activeProvider = activeProvider
                self.conversationAuthority = conversationAuthority
                self.isBootstrapping = isBootstrapping
                self.lifecycleSteps = lifecycleSteps
            }
        }

        enum Action: Equatable {
            case bootstrap(conversationID: UUID?)
            case conversationChanged(UUID?)
            case attach(conversationID: UUID, provider: ProviderSnapshot, authority: ConversationAuthority)
            case lifecycleStep(SessionLifecycleStep)
            case lifecycleResponse(TaskResult<LifecycleCompletion>)
            case detach
        }

        struct LifecycleCompletion: Equatable {
            var conversationID: UUID
            var provider: ProviderSnapshot
            var flushResult: ConversationQueueFlushResult?
        }

        enum SessionLifecycleStep: Equatable {
            case attach(UUID)
            case hydrate(UUID)
            case flush(UUID, ConversationQueueFlushResult?)
        }

        struct SessionError: Error, Equatable {
            var conversationID: UUID?
            var message: String
        }

        internal enum CancelID: Hashable {
            case lifecycle
        }

        @Dependency(\.chatSettings) internal var settings
        @Dependency(\.chatSelection) internal var chatSelection
        @Dependency(\.capabilitySessions) internal var capabilitySessions

        internal let logger = Logger(label: "ChatRoot.SessionCoordinator")

        var body: some ReducerOf<Self> {
            Reduce { state, action in
                switch action {
                case let .conversationChanged(conversationID):
                    return Effect<Action>.send(.bootstrap(conversationID: conversationID))

                case let .bootstrap(conversationID):
                    return bootstrapEffect(conversationID: conversationID)

                case let .attach(conversationID, provider, authority):
                    state.activeConversationID = conversationID
                    state.activeProvider = provider
                    state.conversationAuthority = authority
                    state.isBootstrapping = true
                    state.lifecycleSteps.removeAll()

                    return lifecycleEffect(
                        conversationID: conversationID,
                        provider: provider,
                        authority: authority
                    )

                case let .lifecycleStep(step):
                    state.lifecycleSteps.append(step)
                    return .none

                case let .lifecycleResponse(.success(completion)):
                    state.isBootstrapping = false
                    guard state.activeConversationID == completion.conversationID,
                          state.activeProvider == completion.provider
                    else {
                        return .none
                    }

                    if let flushResult = completion.flushResult, flushResult == .stalled {
                        logger.warning(
                            "Conversation queue flush stalled",
                            metadata: ["conversationID": .string(completion.conversationID.uuidString)]
                        )
                        return .none
                    }

                    guard state.conversationAuthority?.isServerBacked == true else {
                        return .none
                    }

                    return .none

                case let .lifecycleResponse(.failure(error)):
                    state.isBootstrapping = false
                    if let sessionError = error as? SessionError {
                        logger.error(
                            "Failed to bootstrap session",
                            metadata: [
                                "conversationID": .string(sessionError.conversationID?.uuidString ?? "nil"),
                                "error": .string(sessionError.message)
                            ]
                        )
                    } else {
                        logger.error(
                            "Failed to bootstrap session",
                            metadata: [
                                "conversationID": .string("nil"),
                                "error": .string(String(describing: error))
                            ]
                        )
                    }
                    return .none

                case .detach:
                    state.activeConversationID = nil
                    state.activeProvider = nil
                    state.conversationAuthority = nil
                    state.isBootstrapping = false
                    state.lifecycleSteps.removeAll()
                    return .none

                }
            }
        }

        internal func bootstrapEffect(conversationID overrideConversationID: UUID?) -> Effect<Action> {
            .run { [capabilitySessions, settings, chatSelection] send in
                async let sessionStateTask = capabilitySessions.current(.llm)
                async let llmContextTask = chatSelection.llmContext()

                let resolvedConversationID: UUID?
                if let overrideConversationID {
                    resolvedConversationID = overrideConversationID
                } else {
                    resolvedConversationID = await settings.activeConversationId()
                }

                let sessionState = await sessionStateTask
                let llmContext = await llmContextTask

                let provider: ProviderSnapshot?
                if let sessionProvider = sessionState?.provider {
                    provider = sessionProvider
                } else {
                    provider = llmContext.provider
                }

                guard let provider else {
                    await send(.detach)
                    return
                }

                let activeProvider = provider
                let authority = activeProvider.conversationAuthority

                guard let conversationID = resolvedConversationID else {
                    await send(.detach)
                    return
                }

                await send(.attach(
                    conversationID: conversationID,
                    provider: activeProvider,
                    authority: authority
                ))
            }
        }

        internal func lifecycleEffect(
            conversationID: UUID,
            provider: ProviderSnapshot,
            authority: ConversationAuthority
        ) -> Effect<Action> {
            .run { [capabilitySessions, logger] send in
                do {
                    try await capabilitySessions.withLlmSession { session, state in
                        guard let leasedProvider = state.provider else {
                            logger.error(
                                "Lease returned without provider",
                                metadata: [
                                    "conversationID": .string(conversationID.uuidString)
                                ]
                            )
                            throw SessionError(
                                conversationID: conversationID,
                                message: "LLM session missing provider snapshot"
                            )
                        }

                        guard leasedProvider.id == provider.id else {
                            logger.error(
                                "Lease provider does not match selection",
                                metadata: [
                                    "conversationID": .string(conversationID.uuidString),
                                    "leasedProvider.id": .string(leasedProvider.id.uuidString),
                                    "selectedProvider.id": .string(provider.id.uuidString)
                                ]
                            )
                            throw SessionError(
                                conversationID: conversationID,
                                message: "LLM session provider mismatch"
                            )
                        }

                        let attach: @Sendable () async throws -> Void = {
                            await send(.lifecycleStep(.attach(conversationID)))
                        }
                        let hydrate: @Sendable () async throws -> Void = {
                            await send(.lifecycleStep(.hydrate(conversationID)))
                        }

                        do {
                            if authority.requiresQueueing {
                                let flushResult = try await session.performServerBackedLifecycle(
                                    attach: attach,
                                    hydrate: hydrate
                                )

                                await send(.lifecycleStep(.flush(conversationID, flushResult)))

                                await send(
                                    .lifecycleResponse(
                                        .success(
                                            LifecycleCompletion(
                                                conversationID: conversationID,
                                                provider: provider,
                                                flushResult: flushResult
                                            )
                                        )
                                    )
                                )
                            } else {
                                try await attach()
                                try await hydrate()

                                await send(.lifecycleStep(.flush(conversationID, nil)))

                                await send(
                                    .lifecycleResponse(
                                        .success(
                                            LifecycleCompletion(
                                                conversationID: conversationID,
                                                provider: provider,
                                                flushResult: nil
                                            )
                                        )
                                    )
                                )
                            }
                        } catch {
                            logger.error(
                                "Failed to perform lifecycle",
                                metadata: [
                                    "conversationID": .string(conversationID.uuidString),
                                    "error": .string(String(describing: error))
                                ]
                            )
                            throw SessionError(
                                conversationID: conversationID,
                                message: String(describing: error)
                            )
                        }
                    }
                } catch {
                    logger.error(
                        "Failed to acquire session",
                        metadata: [
                            "conversationID": .string(conversationID.uuidString),
                            "error": .string(String(describing: error))
                        ]
                    )
                    let sessionError: SessionError
                    if let error = error as? SessionError {
                        sessionError = error
                    } else {
                        sessionError = SessionError(
                            conversationID: conversationID,
                            message: String(describing: error)
                        )
                    }
                    await send(.lifecycleResponse(.failure(sessionError)))
                }
            }
            .cancellable(id: CancelID.lifecycle, cancelInFlight: true)
        }
    }

}
