import ComposableArchitecture
import Foundation

extension ChatRootFeature {
    func reducerBody() -> some ReducerOf<Self> {
        CombineReducers {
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
                if case .conversation(.sessionEvent(.error)) = action {
                    let attachmentIDs = state.draftSession.consumePendingSendCleanup()
                    guard attachmentIDs.isEmpty == false else { return .none }
                    return cleanupDraftAttachmentsEffect(ids: attachmentIDs)
                }
                return .none

            case let .conversation(.setActiveConversation(conversationID)):
                // Intentional: leaving a conversation acts as full edit-context exit.
                // We do not auto-restore pre-edit draft on switch; see docs/tasks/images.md (Phase 2.5, Intentional behavior).
                let previousConversationID = state.conversation.activeConversationId
                let hasConversationChanged = previousConversationID != conversationID
                let editCleanupEffect: Effect<Action>
                if hasConversationChanged, state.conversation.editingMessageId != nil {
                    state.draftSession.shouldRestoreDraftOnCancel = false
                    let cleanupAttachmentIDs = cancelEditAndCollectCleanupAttachmentIDs(state: &state)
                    editCleanupEffect = cleanupDraftAttachmentsEffect(ids: cleanupAttachmentIDs)
                } else {
                    editCleanupEffect = .none
                }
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
                    editCleanupEffect,
                    .send(.session(.conversationChanged(conversationID))),
                    .send(.draftSession(.setActiveConversation(conversationID))),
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
                    .send(.draftSession(.setActiveConversation(conversationID))),
                    observeConversation(conversationID)
                )

            case let .list(.deleteConfirmed(id)):
                guard state.conversation.activeConversationId == id else { return .none }
                return .send(.conversation(.setActiveConversation(nil)))

            case let .conversation(.updateDraft(text)):
                state.draftSession.updateDraftText(text, for: state.draftSession.activeDraftKey)
                return .none

            case let .conversation(.addDraftAttachments(attachments)):
                state.draftSession.addDraftAttachments(attachments, for: state.draftSession.activeDraftKey)
                return .none

            case let .conversation(.removeDraftAttachment(attachmentID)):
                state.draftSession.removeDraftAttachment(
                    id: attachmentID,
                    for: state.draftSession.activeDraftKey
                )
                return cleanupDraftAttachmentsEffect(ids: [attachmentID])

            case .conversation(.clearDraftAttachments):
                let attachmentIDs = state.draftSession.currentComposerDraft.attachments.map(\.id)
                state.draftSession.clearDraftAttachments(for: state.draftSession.activeDraftKey)
                return cleanupDraftAttachmentsEffect(ids: attachmentIDs)

            case let .conversation(.beginEdit(_, draftBackup, draft)):
                state.draftSession.editingDraftBackup = .init(
                    text: draftBackup,
                    attachments: state.draftSession.currentComposerDraft.attachments
                )
                state.draftSession.shouldRestoreDraftOnCancel = true
                state.draftSession.setComposerDraft(
                    .init(text: draft, attachments: []),
                    for: state.draftSession.activeDraftKey
                )
                return .none

            case .conversation(.cancelEdit):
                let cleanupAttachmentIDs = cancelEditAndCollectCleanupAttachmentIDs(
                    state: &state
                )
                if cleanupAttachmentIDs.isEmpty {
                    return .none
                }
                return cleanupDraftAttachmentsEffect(ids: cleanupAttachmentIDs)

            case .conversation(.submitEdit):
                state.draftSession.shouldRestoreDraftOnCancel = false
                return .none

            case .conversation(._editValidationFailed):
                state.draftSession.shouldRestoreDraftOnCancel = true
                return .none

            case .conversation(._editValidated):
                state.draftSession.shouldRestoreDraftOnCancel = false
                return .none

            case let .conversation(.sendText(text)):
                let normalized = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if normalized.isEmpty == false, state.conversation.editingMessageId == nil {
                    state.draftSession.shouldClearNewDraftOnAccept =
                        state.conversation.activeConversationId == nil
                }
                return .none

            case .conversation(._sendTextValidationFailed):
                state.draftSession.shouldClearNewDraftOnAccept = false
                state.draftSession.pendingSendCleanup = nil
                return .none

            case .conversation(._conversationCreationFailed):
                let attachmentIDs = state.draftSession.consumePendingSendCleanup()
                guard attachmentIDs.isEmpty == false else { return .none }
                return cleanupDraftAttachmentsEffect(ids: attachmentIDs)

            case .conversation(._sendTextValidated):
                let sendRequestId = uuid.next()
                let draftOwner: AttachmentIntakeFeature.JobOwnerRef = .draft(state.draftSession.activeDraftKey)
                let reboundJobIDs = state.attachmentIntake.runningJobIDs(boundTo: draftOwner)
                state.draftSession.stagePendingSendCleanupForCurrentDraft(
                    sendRequestId: sendRequestId,
                    reboundIntakeJobIDs: reboundJobIDs
                )
                for jobID in reboundJobIDs {
                    state.attachmentIntake.bindJobOwner(
                        jobID,
                        owner: .sendWorkItem(sendRequestId),
                        conversationIdAtStart: state.conversation.activeConversationId
                    )
                }
                return .none

            case .conversation(._localSubmissionFinished), .conversation(._serverSubmissionFinished):
                let attachmentIDs = state.draftSession.consumePendingSendCleanup()
                guard attachmentIDs.isEmpty == false else { return .none }
                return cleanupDraftAttachmentsEffect(ids: attachmentIDs)

            case .conversation(._localSubmissionFailed):
                let attachmentIDs = state.draftSession.consumePendingSendCleanup()
                guard attachmentIDs.isEmpty == false else { return .none }
                return cleanupDraftAttachmentsEffect(ids: attachmentIDs)

            case let .attachmentIntake(.delegate(delegateAction)):
                let existingAttachmentIDs = state.draftSession.currentComposerDraft.attachments.map(\.id)
                switch delegateAction {
                case let .ingestGalleryItems(jobId, items, skippedCount):
                    guard items.isEmpty == false else {
                        guard skippedCount > 0 else { return .none }
                        state.conversation.presentedError = attachmentIntakeSkippedMessage(
                            source: .gallery,
                            hasAdded: false
                        )
                        return .none
                    }
                    state.attachmentIntake.bindJobOwner(
                        jobId,
                        owner: .draft(state.draftSession.activeDraftKey),
                        conversationIdAtStart: state.conversation.activeConversationId
                    )
                    return intakeImageDataEffect(
                        jobId: jobId,
                        items,
                        source: .gallery,
                        existingAttachmentIDs: existingAttachmentIDs,
                        initialSkippedCount: skippedCount
                    )
                case let .ingestCameraCapture(jobId, item):
                    state.attachmentIntake.bindJobOwner(
                        jobId,
                        owner: .draft(state.draftSession.activeDraftKey),
                        conversationIdAtStart: state.conversation.activeConversationId
                    )
                    return intakeImageDataEffect(
                        jobId: jobId,
                        [item],
                        source: .camera,
                        existingAttachmentIDs: existingAttachmentIDs
                    )
                case let .ingestFileURLs(jobId, urls):
                    state.attachmentIntake.bindJobOwner(
                        jobId,
                        owner: .draft(state.draftSession.activeDraftKey),
                        conversationIdAtStart: state.conversation.activeConversationId
                    )
                    return intakeFileURLEffect(
                        jobId: jobId,
                        urls,
                        existingAttachmentIDs: existingAttachmentIDs
                    )
                }

            case let ._attachmentIntakeCompleted(report):
                let job = state.attachmentIntake.finishJob(report.jobId)
                var cleanupAttachmentIDs: [UUID] = []
                if report.added.isEmpty == false, let job {
                    switch job.owner {
                    case let .draft(draftKey):
                        state.draftSession.addDraftAttachments(report.added, for: draftKey)
                    case let .sendWorkItem(sendRequestID):
                        let addedIDs = report.added.map(\.id)
                        let wasAppended = state.draftSession.appendPendingSendCleanupAttachments(
                            sendRequestId: sendRequestID,
                            attachmentIDs: addedIDs
                        )
                        if wasAppended == false {
                            cleanupAttachmentIDs.append(contentsOf: addedIDs)
                        }
                    case .tempMessage:
                        cleanupAttachmentIDs.append(contentsOf: report.added.map(\.id))
                    }
                } else if report.added.isEmpty == false {
                    cleanupAttachmentIDs.append(contentsOf: report.added.map(\.id))
                }
                if report.skippedCount > 0 {
                    state.conversation.presentedError = attachmentIntakeSkippedMessage(
                        source: report.source,
                        hasAdded: report.added.isEmpty == false
                    )
                } else if report.added.isEmpty == false {
                    state.conversation.presentedError = nil
                }
                return cleanupDraftAttachmentsEffect(ids: cleanupAttachmentIDs)

            case .list, .conversation:
                return .none

            case .session:
                return .none

            case .draftSession:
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
            Scope(state: \.draftSession, action: \.draftSession) {
                DraftSessionFeature()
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
}
