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

            case let .conversation(.sessionEvent(.conversationDeleted(event))):
                let cleanupIDs = consumeDraftAttachmentCleanupForDeletedConversation(
                    state: &state,
                    conversationId: event.conversationID
                )
                return cleanupAttachmentsEffect(ids: cleanupIDs)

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
                let newConversationDraftKey = ChatDraftKey.newConversation
                let reassignedDraftKey = ChatDraftKey.existing(conversationID)
                let draftAttachmentIDs = state.draftSession.drafts[newConversationDraftKey]?.attachments.map(\.id) ?? []
                let queuedAttachmentIDs = state.draftSession.sendWorkQueue
                    .filter { $0.draftKey == newConversationDraftKey }
                    .flatMap(\.attachmentIDs)
                let reassignedAttachmentIDs = Array(Set(draftAttachmentIDs + queuedAttachmentIDs))
                state.draftSession.rebindDraftKey(from: newConversationDraftKey, to: reassignedDraftKey)
                state.wasStreaming = false
                return .merge(
                    .send(.speech(.stop)),
                    .send(.session(.conversationChanged(conversationID))),
                    .send(.draftSession(.setActiveConversation(conversationID))),
                    observeConversation(conversationID),
                    .run { [storageClient, reassignedAttachmentIDs] _ in
                        guard reassignedAttachmentIDs.isEmpty == false else { return }
                        try await storageClient.attachments.assignConversation(
                            reassignedAttachmentIDs,
                            conversationID
                        )
                    }
                )

            case let .list(.deleteConfirmed(id)):
                let cleanupIDs = consumeDraftAttachmentCleanupForDeletedConversation(
                    state: &state,
                    conversationId: id
                )
                let cleanupEffect = cleanupAttachmentsEffect(ids: cleanupIDs)
                guard state.conversation.activeConversationId == id else { return cleanupEffect }
                return .merge(
                    .send(.conversation(.setActiveConversation(nil))),
                    cleanupEffect
                )

            case let .conversation(.updateDraft(text)):
                guard state.conversation.isDraftMutationLocked == false else { return .none }
                state.draftSession.updateDraftText(text, for: state.draftSession.activeDraftKey)
                return .none

            case let .conversation(.addAttachments(attachments)):
                guard state.conversation.isDraftMutationLocked == false else { return .none }
                let beforeCount = state.draftSession.currentComposerDraft.attachments.count
                state.draftSession.addAttachments(attachments, for: state.draftSession.activeDraftKey)
                let afterCount = state.draftSession.currentComposerDraft.attachments.count
                let acceptedCount = max(0, afterCount - beforeCount)
                let droppedCount = max(0, attachments.count - acceptedCount)
                guard droppedCount > 0 else { return .none }
                Self.logger.warning(
                    "Attachment limit exceeded; presenting limit alert",
                    metadata: [
                        "requestedCount": .stringConvertible(attachments.count),
                        "acceptedCount": .stringConvertible(acceptedCount),
                        "droppedCount": .stringConvertible(droppedCount),
                        "maxCount": .stringConvertible(ComposerDraft.maxAttachmentCount)
                    ]
                )
                return attachmentLimitAlertEffect()

            case let .conversation(.removeAttachment(attachmentID)):
                guard state.conversation.isDraftMutationLocked == false else { return .none }
                state.draftSession.removeAttachment(
                    id: attachmentID,
                    for: state.draftSession.activeDraftKey
                )
                let cleanupIDs = consumeMarkedDeletedForUnsavedDraft(state: &state)
                return cleanupAttachmentsEffect(ids: cleanupIDs)

            case .conversation(.clearAttachments):
                guard state.conversation.isDraftMutationLocked == false else { return .none }
                state.draftSession.clearAttachments(for: state.draftSession.activeDraftKey)
                let cleanupIDs = consumeMarkedDeletedForUnsavedDraft(state: &state)
                return cleanupAttachmentsEffect(ids: cleanupIDs)

            case let .conversation(.beginEdit(messageId, _, draft, attachmentIDs)):
                let incomingConversationId = state.conversation.activeConversationId
                guard incomingConversationId != nil else { return .none }
                guard state.conversation.editSubmissionPhase == .idle else { return .none }
                let incomingEdit = incomingConversationId.map {
                    ChatConversationFeature.State.EditingMessage(
                        conversationId: $0,
                        messageId: messageId
                    )
                }
                let previousEdit = state.conversation.editingMessage
                let cleanupAttachmentIDs: [UUID]
                if previousEdit == incomingEdit {
                    return .none
                }
                if let previousEdit {
                    if previousEdit.conversationId == incomingEdit?.conversationId {
                        cleanupAttachmentIDs = cancelEditAndCollectCleanupAttachmentIDs(
                            state: &state
                        )
                    } else {
                        cleanupAttachmentIDs = cancelEditAndCollectCleanupAttachmentIDs(
                            state: &state,
                            draftKey: .existing(previousEdit.conversationId)
                        )
                    }
                } else {
                    cleanupAttachmentIDs = []
                }
                let currentDraft = state.draftSession.currentComposerDraft
                state.draftSession.editingDraftBackup = .init(
                    text: currentDraft.text,
                    attachments: currentDraft.attachments,
                    initialAttachments: currentDraft.initialAttachments,
                    markedDeleted: currentDraft.markedDeleted
                )
                state.draftSession.shouldRestoreDraftOnCancel = true
                state.draftSession.setComposerDraft(
                    .init(
                        text: draft,
                        attachments: attachmentIDs.map { .init(id: $0) },
                        initialAttachments: attachmentIDs,
                        markedDeleted: []
                    ),
                    for: state.draftSession.activeDraftKey
                )
                return cleanupAttachmentsEffect(ids: cleanupAttachmentIDs)

            case .conversation(.cancelEdit):
                guard state.conversation.editSubmissionPhase == .idle else { return .none }
                let editDraftKey = state.conversation.editingMessage.map {
                    ChatDraftKey.existing($0.conversationId)
                }
                let cleanupAttachmentIDs = cancelEditAndCollectCleanupAttachmentIDs(
                    state: &state,
                    draftKey: editDraftKey
                )
                if cleanupAttachmentIDs.isEmpty {
                    return .none
                }
                return cleanupAttachmentsEffect(ids: cleanupAttachmentIDs)

            case .conversation(.submitEdit):
                return .none

            case .conversation(._editValidationFailed):
                state.draftSession.shouldRestoreDraftOnCancel = true
                return .none

            case .conversation(._editValidated):
                guard let editingMessage = state.conversation.editingMessage else { return .none }
                let editDraftKey = ChatDraftKey.existing(editingMessage.conversationId)
                let editSnapshot = state.draftSession.drafts[editDraftKey] ?? .empty
                let cleanupAttachmentIDs = Array(editSnapshot.markedDeleted)
                let draftBackup = state.draftSession.editingDraftBackup
                state.draftSession.setComposerDraft(draftBackup, for: editDraftKey)
                state.draftSession.editingDraftBackup = .empty
                state.draftSession.shouldRestoreDraftOnCancel = true
                return cleanupAttachmentsEffect(ids: cleanupAttachmentIDs)

            case .conversation(._editRequestSucceeded):
                state.conversation.editingMessage = nil
                state.draftSession.shouldRestoreDraftOnCancel = true
                state.conversation.presentedError = nil
                state.conversation.presentedAppError = nil
                return .none

            case .conversation(._editRequestFailed):
                state.draftSession.shouldRestoreDraftOnCancel = true
                return .none

            case let .conversation(.sendText(text)):
                let normalized = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if normalized.isEmpty == false, state.conversation.isEditing == false {
                    state.draftSession.shouldClearNewDraftOnAccept =
                        state.conversation.activeConversationId == nil
                }
                return .none

            case .conversation(._sendTextValidationFailed):
                state.draftSession.shouldClearNewDraftOnAccept = false
                return .none

            case .conversation(._conversationCreationFailed):
                return .none

            case .conversation(._sendTextValidated):
                let sendSnapshot = state.draftSession.currentComposerDraft
                let markedDeletedIDs = Array(sendSnapshot.markedDeleted)
                let stagedAttachmentIDs = sendSnapshot.attachments.map(\.id)
                state.conversation.pendingSendAttachmentIDs = stagedAttachmentIDs
                let sendRequestId = uuid.next()
                let draftOwner: AttachmentIntakeFeature.JobOwnerRef = .draft(state.draftSession.activeDraftKey)
                let reboundJobIDs = state.attachmentIntake.runningJobIDs(boundTo: draftOwner)
                state.draftSession.stagePendingSendCleanupForCurrentDraft(
                    sendRequestId: sendRequestId,
                    reboundIntakeJobIDs: reboundJobIDs,
                    attachmentIDs: stagedAttachmentIDs
                )
                for jobID in reboundJobIDs {
                    state.attachmentIntake.bindJobOwner(
                        jobID,
                        owner: .sendOwner(sendRequestId),
                        conversationIdAtStart: state.conversation.activeConversationId
                    )
                }
                return cleanupAttachmentsEffect(ids: markedDeletedIDs)

            case let .conversation(._localSubmissionFinished(_, messageIDs)):
                let consumeCount = max(1, messageIDs.count)
                _ = state.draftSession.consumeSendCleanup(count: consumeCount)
                return .none

            case let .attachmentIntake(.delegate(delegateAction)):
                switch delegateAction {
                case .limitExceeded:
                    Self.logger.warning(
                        "Attachment limit exceeded before intake start; presenting limit alert",
                        metadata: ["maxCount": .stringConvertible(ComposerDraft.maxAttachmentCount)]
                    )
                    return attachmentLimitAlertEffect()
                case let .ingestGalleryItems(jobId, items, skippedCount):
                    guard items.isEmpty == false else {
                        guard skippedCount > 0 else { return .none }
                        Self.logger.warning(
                            "Attachment intake skipped items; presenting intake alert",
                            metadata: [
                                "source": .string("\(AttachmentIntakeReport.Source.gallery)"),
                                "hasAdded": .string("false"),
                                "skippedCount": .stringConvertible(skippedCount)
                            ]
                        )
                        return attachmentIntakeAlertEffect(source: .gallery, hasAdded: false)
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
                        conversationId: state.draftSession.activeConversationId,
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
                        conversationId: state.draftSession.activeConversationId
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
                        conversationId: state.draftSession.activeConversationId
                    )
                case let .ingestPastedItems(jobId, items, skippedCount):
                    guard items.isEmpty == false else {
                        guard skippedCount > 0 else { return .none }
                        Self.logger.warning(
                            "Attachment intake skipped items; presenting intake alert",
                            metadata: [
                                "source": .string("\(AttachmentIntakeReport.Source.paste)"),
                                "hasAdded": .string("false"),
                                "skippedCount": .stringConvertible(skippedCount)
                            ]
                        )
                        return attachmentIntakeAlertEffect(source: .paste, hasAdded: false)
                    }
                    state.attachmentIntake.bindJobOwner(
                        jobId,
                        owner: .draft(state.draftSession.activeDraftKey),
                        conversationIdAtStart: state.conversation.activeConversationId
                    )
                    return intakeImageDataEffect(
                        jobId: jobId,
                        items,
                        source: .paste,
                        conversationId: state.draftSession.activeConversationId,
                        initialSkippedCount: skippedCount
                    )
                case let .ingestDroppedItems(jobId, items, skippedCount):
                    guard items.isEmpty == false else {
                        guard skippedCount > 0 else { return .none }
                        Self.logger.warning(
                            "Attachment intake skipped items; presenting intake alert",
                            metadata: [
                                "source": .string("\(AttachmentIntakeReport.Source.dragAndDrop)"),
                                "hasAdded": .string("false"),
                                "skippedCount": .stringConvertible(skippedCount)
                            ]
                        )
                        return attachmentIntakeAlertEffect(source: .dragAndDrop, hasAdded: false)
                    }
                    state.attachmentIntake.bindJobOwner(
                        jobId,
                        owner: .draft(state.draftSession.activeDraftKey),
                        conversationIdAtStart: state.conversation.activeConversationId
                    )
                    return intakeImageDataEffect(
                        jobId: jobId,
                        items,
                        source: .dragAndDrop,
                        conversationId: state.draftSession.activeConversationId,
                        initialSkippedCount: skippedCount
                    )
                }

            case .attachmentIntake(.inputUnsupportedByModel):
                return attachmentUnsupportedByModelAlertEffect()

            case let ._attachmentIntakeCompleted(report):
                let job = state.attachmentIntake.finishJob(report.jobId)
                var didClampToAttachmentLimit = false
                var overflowAttachmentIDs: [UUID] = []
                if report.added.isEmpty == false, let job {
                    switch job.owner {
                    case let .draft(draftKey):
                        let beforeCount = (state.draftSession.drafts[draftKey] ?? .empty).attachments.count
                        state.draftSession.addAttachments(report.added, for: draftKey)
                        let afterCount = (state.draftSession.drafts[draftKey] ?? .empty).attachments.count
                        let acceptedCount = max(0, afterCount - beforeCount)
                        didClampToAttachmentLimit = report.added.count > acceptedCount
                        if didClampToAttachmentLimit {
                            overflowAttachmentIDs = Array(report.added.dropFirst(acceptedCount).map(\.id))
                        }
                    case let .sendOwner(sendRequestID):
                        let addedIDs = report.added.map(\.id)
                        let wasAppended = state.draftSession.appendPendingSendCleanupAttachments(
                            sendRequestId: sendRequestID,
                            attachmentIDs: addedIDs
                        )
                        state.draftSession.markSendWorkIntakeJobCompleted(
                            sendRequestId: sendRequestID,
                            jobId: report.jobId
                        )
                        _ = wasAppended
                    }
                } else if let job, case let .sendOwner(sendRequestID) = job.owner {
                    state.draftSession.markSendWorkIntakeJobCompleted(
                        sendRequestId: sendRequestID,
                        jobId: report.jobId
                    )
                }
                let intakeAlertEffect: Effect<Action> = report.skippedCount > 0
                    ? {
                        let hasAdded = report.added.isEmpty == false
                        Self.logger.warning(
                            "Attachment intake skipped items; presenting intake alert",
                            metadata: [
                                "source": .string("\(report.source)"),
                                "hasAdded": .string(hasAdded ? "true" : "false"),
                                "skippedCount": .stringConvertible(report.skippedCount)
                            ]
                        )
                        return attachmentIntakeAlertEffect(source: report.source, hasAdded: hasAdded)
                    }()
                    : .none
                if report.added.isEmpty == false && report.skippedCount == 0 {
                    state.conversation.presentedError = nil
                    state.conversation.presentedAppError = nil
                }
                let clampAlertEffect: Effect<Action> = didClampToAttachmentLimit
                    ? {
                        Self.logger.warning(
                            "Attachment limit exceeded during intake; presenting limit alert",
                            metadata: [
                                "source": .string("\(report.source)"),
                                "addedCount": .stringConvertible(report.added.count),
                                "maxCount": .stringConvertible(ComposerDraft.maxAttachmentCount)
                            ]
                        )
                        return attachmentLimitAlertEffect()
                    }()
                    : .none
                let overflowCleanupEffect = cleanupAttachmentsEffect(ids: overflowAttachmentIDs)
                guard state.attachmentIntake.isAttachmentIntakeInFlight == false,
                      let pendingAutosubmit = state.pendingAudioAutosubmit
                else {
                    return .merge(intakeAlertEffect, clampAlertEffect, overflowCleanupEffect)
                }
                state.pendingAudioAutosubmit = nil
                let resumeAudioEffect: Effect<Action> =
                    state.audio.isSuppressed ? .send(.audio(.resumeForPlayback)) : .none
                guard pendingAutosubmit.conversationId == state.conversation.activeConversationId else {
                    return .merge(
                        intakeAlertEffect,
                        clampAlertEffect,
                        overflowCleanupEffect,
                        resumeAudioEffect,
                        updateIdleTimer(state: state)
                    )
                }
                return .merge(
                    intakeAlertEffect,
                    clampAlertEffect,
                    overflowCleanupEffect,
                    .send(.conversation(.sendText(pendingAutosubmit.text))),
                    resumeAudioEffect,
                    updateIdleTimer(state: state)
                )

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
                guard state.attachmentIntake.isAttachmentIntakeInFlight == false else {
                    if state.pendingAudioAutosubmit == nil {
                        state.pendingAudioAutosubmit = .init(
                            text: message,
                            conversationId: state.conversation.activeConversationId
                        )
                    }
                    let pauseEffect: Effect<Action> =
                        state.audio.isSuppressed ? .none : .send(.audio(.pauseForPlayback))
                    return .merge(
                        pauseEffect,
                        updateIdleTimer(state: state)
                    )
                }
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
