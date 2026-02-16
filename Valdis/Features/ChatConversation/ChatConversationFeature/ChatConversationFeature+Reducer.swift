import ComposableArchitecture
import Foundation
import Logging

extension ChatConversationFeature {
    func reduce(into state: inout State, action: Action) -> Effect<Action> {
        switch action {
        case let .sessionConnectivityChanged(sessionState):
            state.sessionState = sessionState
            state.isSessionConnected = sessionState.isConnected
            guard state.activeConversationId != nil else { return .none }
            let provider = sessionState.provider
            switch sessionState.phase {
            case .connected, .noop:
                guard state.connectionState != .connected else { return .none }
                return .send(.sessionEvent(.connected))

            case .failed:
                guard state.connectionState != .failed else { return .none }
                let message = sessionFailureDisplayMessage(
                    provider: provider,
                    failure: sessionState.failure
                )
                let payload = RealtimeErrorPayload(message: message)
                return .send(.sessionEvent(.error(payload)))

            case .connecting, .idle, .disconnecting:
                guard state.connectionState == .connected else { return .none }
                let disconnection = RealtimeSessionDisconnection(
                    reason: sessionState.failure.map {
                        sessionFailureDisplayMessage(provider: provider, failure: $0)
                    },
                    willRetry: sessionState.phase == .connecting
                )
                    return .send(.sessionEvent(.disconnected(disconnection)))
            }

        case let .conversationSnapshotUpdated(snapshot):
            guard snapshot.id == state.activeConversationId else { return .none }
            state.conversationState = snapshot.state
            return .none

        case let .setActiveConversation(id):
            let previousConversationId = state.activeConversationId
            let previousDraftKey = state.activeDraftKey
            let isSameConversation = previousConversationId == id
            let providerWasNil = state.sessionState?.provider == nil
            let wasConnected = state.hasConnectedSession
            let shouldBootstrap = id != nil && (
                isSameConversation == false ||
                    providerWasNil ||
                    wasConnected == false
            )

            if isSameConversation, shouldBootstrap == false {
                return .none
            }

            var editCleanupEffect: Effect<Action> = .none
            if previousConversationId != id, state.isEditing {
                let cleanupAttachmentIDs = cancelEditAndCollectCleanupAttachmentIDs(
                    state: &state,
                    draftKey: previousDraftKey
                )
                editCleanupEffect = cleanupDraftAttachmentsEffect(ids: cleanupAttachmentIDs)
            }

            if id == nil {
                state.isSending = false
                state.pendingSentMessageId = nil
            } else if let previousConversationId, previousConversationId != id {
                state.isSending = false
                state.pendingSentMessageId = nil
            }

            state.activeConversationId = id
            state.sendValidationState = .idle
            state.editingMessageId = nil
            state.editingDraftBackup = .empty
            if id == nil || (shouldBootstrap && providerWasNil) {
                state.hasRequestedPrimarySync = false
            }
            state.isSessionConnected = false
            state.presentedError = nil
            state.isFlushInFlight = false
            state.historyPhase = .idle
            if id == nil {
                state.connectionState = .idle
            } else if shouldBootstrap {
                state.connectionState = .connecting
            }

            var effects: [Effect<Action>] = [
                editCleanupEffect,
                .run { [chatSettings] _ in
                    await chatSettings.setActiveConversationId(id)
                }
            ]

            if let previousConversationId {
                effects.append(.cancel(id: CancelID.flush(previousConversationId)))
                effects.append(.cancel(id: CancelID.historySync(previousConversationId)))
            }

            effects.append(.cancel(id: CancelID.sessionStream))

            if let id, shouldBootstrap {
                if state.shouldSyncHistory {
                    state.historyPhase = .syncing
                    effects.append(historySyncEffect(conversationId: id))
                }
                effects.append(bootstrapSessionEffect(conversationId: id))
            }
            if let sessionState = state.sessionState {
                effects.append(.send(.sessionConnectivityChanged(sessionState)))
            }

            return .merge(effects)

        case let .sendText(text):
            guard state.editingMessageId == nil else { return .none }
            let normalized = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard normalized.isEmpty == false else { return .none }
            state.presentedError = nil
            state.sendValidationState = .validating
            state.shouldClearNewDraftOnAccept = state.activeConversationId == nil
            let promptMode = state.promptMode

            return .run { [
                chatSelection,
                normalized,
                promptMode,
                promptTemplates,
                tokenCounter
            ] send in
                let selectionContext = await chatSelection.llmContext()
                let orchestrator = PromptOrchestrator(promptTemplates: promptTemplates)
                let validation = await validateUserMessage(
                    normalized,
                    promptMode: promptMode,
                    selectionContext: selectionContext,
                    promptOrchestrator: orchestrator,
                    tokenCounter: tokenCounter
                )
                switch validation {
                case .accepted:
                    await send(._sendTextValidated(normalized))
                case let .rejected(message):
                    await send(._sendTextValidationFailed(message))
                }
            }

        case let ._sendTextValidationFailed(message):
            state.sendValidationState = .rejected
            state.presentedError = message
            state.shouldClearNewDraftOnAccept = false
            return .none

        case let .updateDraft(draft):
            state.updateDraftText(draft, for: state.activeDraftKey)
            return .none

        case let .addDraftAttachments(attachments):
            state.addDraftAttachments(attachments, for: state.activeDraftKey)
            return .none

        case let .removeDraftAttachment(attachmentID):
            state.removeDraftAttachment(id: attachmentID, for: state.activeDraftKey)
            return cleanupDraftAttachmentsEffect(ids: [attachmentID])

        case .clearDraftAttachments:
            let attachmentIDs = state.currentComposerDraft.attachments.map(\.id)
            state.clearDraftAttachments(for: state.activeDraftKey)
            return cleanupDraftAttachmentsEffect(ids: attachmentIDs)

        case let .ingestGalleryItems(items, skippedCount):
            guard state.isAttachmentIntakeInFlight == false else { return .none }
            guard items.isEmpty == false else {
                guard skippedCount > 0 else { return .none }
                state.presentedError = intakeSkippedMessage(
                    for: .init(
                        source: .gallery,
                        added: [],
                        skippedCount: skippedCount,
                        draftKey: state.activeDraftKey
                    )
                )
                return .none
            }
            state.isAttachmentIntakeInFlight = true
            let existingAttachmentIDs = state.currentComposerDraft.attachments.map(\.id)
            return intakeImageDataEffect(
                items,
                source: .gallery,
                existingAttachmentIDs: existingAttachmentIDs,
                draftKey: state.activeDraftKey,
                initialSkippedCount: skippedCount
            )

        case let .ingestCameraCapture(item):
            guard state.isAttachmentIntakeInFlight == false else { return .none }
            state.isAttachmentIntakeInFlight = true
            let existingAttachmentIDs = state.currentComposerDraft.attachments.map(\.id)
            return intakeImageDataEffect(
                [item],
                source: .camera,
                existingAttachmentIDs: existingAttachmentIDs,
                draftKey: state.activeDraftKey
            )

        case let .ingestFileURLs(urls):
            guard state.isAttachmentIntakeInFlight == false else { return .none }
            state.isAttachmentIntakeInFlight = true
            let existingAttachmentIDs = state.currentComposerDraft.attachments.map(\.id)
            return intakeFileURLEffect(
                urls,
                existingAttachmentIDs: existingAttachmentIDs,
                draftKey: state.activeDraftKey
            )

        case let ._intakeCompleted(report):
            state.isAttachmentIntakeInFlight = false
            if report.added.isEmpty == false {
                state.addDraftAttachments(report.added, for: report.draftKey)
            }
            if report.skippedCount > 0 {
                state.presentedError = intakeSkippedMessage(for: report)
            } else if report.added.isEmpty == false {
                state.presentedError = nil
            }
            return .none

        case .cameraButtonTapped:
            guard state.isCameraPickerPresented == false,
                  state.isGalleryPickerPresented == false,
                  state.isFileImporterPresented == false,
                  state.isAttachmentIntakeInFlight == false else { return .none }
            state.isCameraPickerPresented = true
            return .none

        case .galleryButtonTapped:
            guard state.isGalleryPickerPresented == false,
                  state.isCameraPickerPresented == false,
                  state.isFileImporterPresented == false,
                  state.isAttachmentIntakeInFlight == false else { return .none }
            state.isGalleryPickerPresented = true
            return .none

        case .attachFileButtonTapped:
            guard state.isFileImporterPresented == false,
                  state.isGalleryPickerPresented == false,
                  state.isCameraPickerPresented == false,
                  state.isAttachmentIntakeInFlight == false else { return .none }
            state.isFileImporterPresented = true
            return .none

        case let .setCameraPickerPresented(isPresented):
            if isPresented {
                state.isGalleryPickerPresented = false
                state.isFileImporterPresented = false
            }
            state.isCameraPickerPresented = isPresented
            return .none

        case let .setGalleryPickerPresented(isPresented):
            if isPresented {
                state.isCameraPickerPresented = false
                state.isFileImporterPresented = false
            }
            state.isGalleryPickerPresented = isPresented
            return .none

        case let .setFileImporterPresented(isPresented):
            if isPresented {
                state.isCameraPickerPresented = false
                state.isGalleryPickerPresented = false
            }
            state.isFileImporterPresented = isPresented
            return .none

        case let .beginEdit(messageId, draftBackup, draft):
            state.editingMessageId = messageId
            state.editingDraftBackup = .init(
                text: draftBackup,
                attachments: state.currentComposerDraft.attachments
            )
            state.shouldRestoreDraftOnCancel = true
            state.presentedError = nil
            state.setComposerDraft(.init(text: draft, attachments: []), for: state.activeDraftKey)
            return .none

        case .cancelEdit:
            let cleanupAttachmentIDs = cancelEditAndCollectCleanupAttachmentIDs(
                state: &state,
                draftKey: state.activeDraftKey
            )
            if cleanupAttachmentIDs.isEmpty {
                return .none
            }
            return cleanupDraftAttachmentsEffect(ids: cleanupAttachmentIDs)

        case let .submitEdit(text):
            guard state.editingMessageId != nil else { return .none }
            let normalized = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard normalized.isEmpty == false else { return .none }
            state.presentedError = nil
            let promptMode = state.promptMode
            state.shouldRestoreDraftOnCancel = false

            return .run { [
                chatSelection,
                normalized,
                promptMode,
                promptTemplates,
                tokenCounter
            ] send in
                let selectionContext = await chatSelection.llmContext()
                let orchestrator = PromptOrchestrator(promptTemplates: promptTemplates)
                let validation = await validateUserMessage(
                    normalized,
                    promptMode: promptMode,
                    selectionContext: selectionContext,
                    promptOrchestrator: orchestrator,
                    tokenCounter: tokenCounter
                )
                switch validation {
                case .accepted:
                    await send(._editValidated(normalized))
                case let .rejected(message):
                    await send(._editValidationFailed(message))
                }
            }

        case let ._sendTextValidated(normalized):
            state.presentedError = nil

            if let provider = state.provider,
               provider.requiresConnection,
               provider.hasConfiguredEndpoint == false {
                state.sendValidationState = .rejected
                state.presentedError = "Endpoint is not configured. Add a Base URL and try again."
                state.isSending = false
                state.pendingSentMessageId = nil
                return .none
            }

            state.sendValidationState = .accepted
            let draftKey = state.activeDraftKey
            let draftAttachmentIDs = state.currentComposerDraft.attachments.map(\.id)
            state.setDraft("", for: draftKey)

            var conversationId = state.activeConversationId
            var createdConversationId: UUID?

            if conversationId == nil {
                let newId = uuid.next()
                conversationId = newId
                createdConversationId = newId
                state.activeConversationId = newId
                state.presentedError = nil
                state.isSessionConnected = false
                state.hasRequestedPrimarySync = false
                state.isFlushInFlight = false
                state.connectionState = .connecting
            }

            guard let conversationId else { return .none }

            var effects: [Effect<Action>] = []
            if let createdConversationId {
                effects.append(.send(.delegate(.activeConversationCreated(createdConversationId))))
            }
            effects.append(cleanupDraftAttachmentsEffect(ids: draftAttachmentIDs))

            if state.shouldClearNewDraftOnAccept {
                state.clearDraft(for: .newConversation)
            }
            state.shouldClearNewDraftOnAccept = false

            let messageId = uuid.next()
            let now = date()

            if state.provider?.conversationAuthority == .remote {
                state.isSending = true
                state.pendingSentMessageId = messageId
            }

            let resolvedConversationID = conversationId
            let createdConversationID = createdConversationId
            let timestamp = now
            let shouldFlushImmediately = state.historyPhase == .idle
            let promptMode = state.promptMode
            let messageOrigin: MessageOrigin = promptMode == .voice ? .stt : .text

            effects.append(
                .run { [
                    chatSettings,
                    chatSelection,
                    capabilitySessions,
                    capabilityStore,
                    localMessageFacet,
                    timestamp,
                    serverBackedMessageFacet,
                    promptMode,
                    messageOrigin,
                    resolvedConversationID,
                    messageId,
                    normalized,
                    shouldFlushImmediately,
                    uuid
                ] send in
                    sendLogger.info(
                        "stage_temp_message_enqueued",
                        metadata: sendMetadata(
                            conversationId: resolvedConversationID,
                            extra: [
                                "message_id": .string(messageId.uuidString.lowercased()),
                                "text_length": .string("\(normalized.count)")
                            ]
                        )
                    )
                    if let createdConversationID {
                        await chatSettings.setActiveConversationId(createdConversationID)
                    }

                    let selectionContext = await chatSelection.llmContext()
                    guard let provider = selectionContext.provider else {
                        let payload = RealtimeErrorPayload(
                            message: "Missing provider snapshot"
                        )
                        await send(.sessionEvent(.error(payload)))
                        return
                    }

                    let selection = selectionContext.selection
                    let authority = provider.conversationAuthority
                    let voiceGenderHint = await resolveVoiceGenderHint(
                        capabilityStore: capabilityStore,
                        capabilitySessions: capabilitySessions
                    )

                    if authority.isServerBacked {
                        let stageRequest = ServerBackedMessageStageRequest(
                            provider: provider,
                            conversationID: resolvedConversationID,
                            messageID: messageId,
                            text: normalized,
                            origin: messageOrigin,
                            createdAt: timestamp,
                            isNewConversation: createdConversationID != nil
                        )

                        do {
                            try await serverBackedMessageFacet.stage(stageRequest)
                            sendLogger.info(
                                "stage_effect_finished",
                                metadata: sendMetadata(
                                    conversationId: resolvedConversationID,
                                    extra: [
                                        "message_id": .string(messageId.uuidString.lowercased()),
                                        "should_flush_immediately": .bool(shouldFlushImmediately)
                                    ]
                                )
                            )
                        } catch {
                            sendLogger.error(
                                "stage_effect_failed",
                                metadata: sendMetadata(
                                    conversationId: resolvedConversationID,
                                    extra: [
                                        "message_id": .string(messageId.uuidString.lowercased()),
                                        "error": .string(String(describing: error))
                                    ]
                                )
                            )
                            if let createdConversationID {
                                await send(
                                    ._conversationCreationFailed(
                                        createdConversationID,
                                        String(describing: error)
                                    )
                                )
                            }
                            return
                        }
                    }

                    if let createdConversationID {
                        let startup = SessionStartup(
                            queueOperations: [],
                            recovery: .init(conversationId: createdConversationID)
                        )
                        await send(
                            ._startSession(
                                conversationId: createdConversationID,
                                provider: provider,
                                startup: startup
                            )
                        )
                    }

                    if authority.isServerBacked {
                        if shouldFlushImmediately {
                            sendLogger.debug(
                                "stage_requesting_flush",
                                metadata: sendMetadata(
                                    conversationId: resolvedConversationID,
                                    extra: ["message_id": .string(messageId.uuidString.lowercased())]
                                )
                            )
                            await send(.flushBufferedMessages)
                        } else {
                            sendLogger.debug(
                                "stage_waiting_for_history_phase",
                                metadata: sendMetadata(
                                    conversationId: resolvedConversationID,
                                    extra: ["message_id": .string(messageId.uuidString.lowercased())]
                                )
                            )
                        }
                        return
                    }

                    let requestID = messageId
                    let responseID = uuid.next()
                    let ingestRequest = LocalMessageRequest(
                        session: nil,
                        conversationID: resolvedConversationID,
                        items: [
                            ConversationItemsCreateEvent.Item(
                                text: normalized,
                                id: messageId
                            )
                        ],
                        model: selection?.resourceID,
                        params: selection?.params,
                        source: .ui,
                        replyTo: messageId,
                        requestID: requestID,
                        responseID: responseID,
                        promptMode: promptMode,
                        voiceGenderHint: voiceGenderHint
                    )

                    do {
                        sendLogger.info(
                            "local_submit_started",
                            metadata: sendMetadata(
                                conversationId: resolvedConversationID,
                                extra: ["message_id": .string(messageId.uuidString.lowercased())]
                            )
                        )
                        try await localMessageFacet.ingest(ingestRequest)
                        await send(
                            ._localSubmissionFinished(
                                resolvedConversationID,
                                [messageId]
                            )
                        )
                        let responseRequest = LocalMessageRequest(
                            session: nil,
                            conversationID: resolvedConversationID,
                            items: [],
                            model: selection?.resourceID,
                            params: selection?.params,
                            source: .ui,
                            replyTo: messageId,
                            requestID: requestID,
                            responseID: responseID,
                            promptMode: promptMode,
                            voiceGenderHint: voiceGenderHint
                        )
                        try await localMessageFacet.startResponse(responseRequest)
                        sendLogger.info(
                            "local_submit_finished",
                            metadata: sendMetadata(
                                conversationId: resolvedConversationID,
                                extra: ["message_id": .string(messageId.uuidString.lowercased())]
                            )
                        )
                    } catch {
                        sendLogger.error(
                            "local_submit_failed",
                            metadata: sendMetadata(
                                conversationId: resolvedConversationID,
                                extra: ["error": .string(String(describing: error))]
                            )
                        )
                        let payload = RealtimeErrorPayload(message: userFacingErrorMessage(error))
                        await send(.sessionEvent(.error(payload)))
                        await send(._localSubmissionFailed(resolvedConversationID))
                    }
                }
            )

            return .merge(effects)

        case let ._editValidationFailed(message):
            state.presentedError = message
            state.shouldRestoreDraftOnCancel = true
            return .none

        case let ._editValidated(normalized):
            guard let conversationId = state.activeConversationId else { return .none }
            guard let messageId = state.editingMessageId else { return .none }
            let providerSnapshot = state.provider
            let isServerBacked = providerSnapshot?.conversationAuthority.isServerBacked ?? false
            let requestId = uuid.next()
            let promptMode = state.promptMode
            state.presentedError = nil
            state.shouldRestoreDraftOnCancel = false

            return .run { [
                serverBackedMessageFacet,
                conversationId,
                messageId,
                normalized,
                isServerBacked,
                requestId,
                localMessageFacet,
                chatSelection,
                capabilitySessions,
                capabilityStore,
                uuid,
                promptMode,
                providerSnapshot,
                appSettings
            ] send in
                let voiceGenderHint = await resolveVoiceGenderHint(
                    capabilityStore: capabilityStore,
                    capabilitySessions: capabilitySessions
                )
                if isServerBacked {
                    do {
                        let selectionContext = await chatSelection.llmContext()
                        guard let provider = selectionContext.provider else {
                            await send(._editRequestFailed("Provider unavailable"))
                            return
                        }
                        guard providerSnapshot?.id == provider.id else {
                            await send(._editRequestFailed("Provider changed"))
                            return
                        }
                        guard let model = selectionContext.selection?.resourceID,
                              model.isEmpty == false else {
                            await send(._editRequestFailed("Missing model selection"))
                            return
                        }
                        let languageCode = await MainActor.run {
                            appSettings().withState { $0.languageCode }
                        }
                        let responseEnvelope = ConversationItemsCreateEvent.ResponseEnvelope(
                            response_id: uuid.next(),
                            reply_to: messageId,
                            model: model,
                            params: selectionContext.selection?.params,
                            prompt_mode: promptMode,
                            language_code: languageCode,
                            voice_gender_hint: voiceGenderHint
                        )
                        let request = ServerBackedMessageEditRequest(
                            conversationID: conversationId,
                            messageID: messageId,
                            text: normalized,
                            requestID: requestId,
                            createResponse: responseEnvelope
                        )
                        try await serverBackedMessageFacet.edit(request)
                    } catch {
                        await send(._editRequestFailed(String(describing: error)))
                    }
                    await send(.cancelEdit)
                    return
                }

                do {
                    let editRequest = LocalMessageEditRequest(
                        conversationID: conversationId,
                        messageID: messageId,
                        text: normalized,
                        requestID: requestId
                    )
                    try await localMessageFacet.edit(editRequest)
                } catch {
                    await send(._editRequestFailed(String(describing: error)))
                    return
                }

                let selectionContext = await chatSelection.llmContext()
                guard let provider = selectionContext.provider else {
                    sendLogger.error(
                        "local_edit_missing_provider",
                        metadata: sendMetadata(
                            conversationId: conversationId,
                            extra: ["message_id": .string(messageId.uuidString.lowercased())]
                        )
                    )
                    await send(._editRequestFailed("Provider unavailable"))
                    return
                }
                guard providerSnapshot?.id == provider.id else {
                    sendLogger.error(
                        "local_edit_provider_changed",
                        metadata: sendMetadata(
                            conversationId: conversationId,
                            extra: ["message_id": .string(messageId.uuidString.lowercased())]
                        )
                    )
                    await send(._editRequestFailed("Provider changed"))
                    return
                }
                let selection = selectionContext.selection
                let responseRequest = LocalMessageRequest(
                    conversationID: conversationId,
                    items: [],
                    model: selection?.resourceID,
                    params: selection?.params,
                    source: .ui,
                    replyTo: messageId,
                    requestID: uuid.next(),
                    responseID: uuid.next(),
                    promptMode: promptMode,
                    voiceGenderHint: voiceGenderHint
                )
                do {
                    try await localMessageFacet.startResponse(responseRequest)
                } catch {
                    sendLogger.error(
                        "local_edit_start_failed",
                        metadata: sendMetadata(
                            conversationId: conversationId,
                            extra: [
                                "message_id": .string(messageId.uuidString.lowercased()),
                                "error": .string(String(describing: error))
                            ]
                        )
                    )
                    await send(._editRequestFailed(String(describing: error)))
                }
                await send(.cancelEdit)
            }

        case let ._editRequestFailed(message):
            state.presentedError = message
            return .none

        case .stopActiveInference:
            guard let conversationId = state.activeConversationId else { return .none }
            guard let provider = state.provider else { return .none }
            let isServerBacked = provider.conversationAuthority.isServerBacked
            return .run { [localMessageFacet, serverBackedMessageFacet, conversationId, isServerBacked] _ in
                if isServerBacked {
                    await serverBackedMessageFacet.cancelActiveInference(conversationId)
                } else {
                    await localMessageFacet.cancelActiveInference(conversationId)
                }
            }

        case .retryActiveInference:
            guard let conversationId = state.activeConversationId else { return .none }
            let isLocalProvider = state.isLocalProvider

            if state.presentedError != nil {
                state.presentedError = nil
            }
            return .run { [storageClient, conversationId, isLocalProvider] send in
                do {
                    let pending = try await storageClient.tempHistory.pendingMessages(conversationId)
                    if pending.isEmpty || isLocalProvider {
                        await send(._retryActiveInferenceNoPending)
                    } else {
                        await send(.flushBufferedMessages)
                    }
                } catch {
                    if isLocalProvider {
                        await send(._retryActiveInferenceNoPending)
                    } else {
                        await send(.flushBufferedMessages)
                    }
                }
            }

        case ._retryActiveInferenceNoPending:
            guard let conversationId = state.activeConversationId else { return .none }
            guard let provider = state.provider else { return .none }
            let promptMode = state.promptMode
            if provider.conversationAuthority.isServerBacked {
                return resumeResponseAfterHistoryIfNeeded(
                    state: state,
                    conversationId: conversationId,
                    promptMode: promptMode
                )
            } else {
                return retryLocalResponse(
                    state: state,
                    conversationId: conversationId,
                    promptMode: promptMode
                )
            }

        case .requestHistory(shouldFlush: _):
            return .none

        case .flushBufferedMessages:
            guard let activeConversationId = state.activeConversationId else {
                sendLogger.debug("flush_skipped_no_active_conversation")
                return .none
            }
            if state.isLocalProvider {
                sendLogger.debug(
                    "flush_skipped_local_provider",
                    metadata: sendMetadata(conversationId: activeConversationId)
                )
                return .none
            }
            guard state.historyPhase == .idle else {
                sendLogger.debug(
                    "flush_skipped_history_phase",
                    metadata: sendMetadata(
                        conversationId: activeConversationId,
                        extra: ["history_phase": state.historyPhase.metadataValue]
                    )
                )
                return .none
            }
            sendLogger.debug(
                "flush_accepted",
                metadata: sendMetadata(
                    conversationId: activeConversationId
                )
            )
            return flushBufferedIfNeeded(state: &state, conversationId: activeConversationId)

        case .delegate:
            return .none

        case let ._historySyncFinished(conversationId, status):
            guard state.activeConversationId == conversationId else { return .none }
            switch status {
            case .success:
                state.historyPhase = .idle
                state.presentedError = nil
                let flushEffect: Effect<Action> = state.isLocalProvider
                    ? .none
                    : flushBufferedIfNeeded(state: &state, conversationId: conversationId)
                let resumeEffect = resumeResponseAfterHistoryIfNeeded(
                    state: state,
                    conversationId: conversationId,
                    promptMode: state.promptMode
                )
                return .merge(flushEffect, resumeEffect)

            case let .failed(error):
                state.historyPhase = .failed(error.message)
                state.presentedError = error.message
                state.isFlushInFlight = false
                return .none

            case .skipped:
                state.historyPhase = .idle
                state.isFlushInFlight = false
                guard let provider = state.provider else { return .none }
                if provider.conversationAuthority.isServerBacked {
                    resumeLogger.debug(
                        "history_sync_skipped_server_provider",
                        metadata: ["provider_id": .string(provider.id.uuidString.lowercased())]
                    )
                }
                guard state.isLocalProvider == false else { return .none }
                return flushBufferedIfNeeded(state: &state, conversationId: conversationId)
        }

    case let .sessionEvent(event):
        return handleSessionEvent(event, state: &state)

        case let ._startSession(conversationId, provider, startup):
            guard state.activeConversationId == conversationId else { return .none }
            if state.sessionState?.provider?.id != provider.id {
                state.hasRequestedPrimarySync = false
            }
            state.connectionState = .connecting
            var effects: [Effect<Action>] = []
            if provider.conversationAuthority.isServerBacked == false {
                state.historyPhase = .idle
                effects.append(.cancel(id: CancelID.historySync(conversationId)))
            }
            effects.append(
                sessionSubscriptionEffect(
                conversationId: conversationId,
                provider: provider,
                startup: startup
            )
            )
            return .merge(effects)

        case let ._localSubmissionFinished(conversationId, _):
            state.isFlushInFlight = false
            guard state.activeConversationId == conversationId else { return .none }
            state.presentedError = nil
            return .none

        case let ._serverSubmissionFinished(conversationId, _):
            state.isFlushInFlight = false
            guard state.activeConversationId == conversationId else { return .none }
            state.presentedError = nil
            return .none

        case let ._flushDeferred(conversationId):
            if state.activeConversationId == conversationId {
                state.presentedError = nil
                state.isFlushInFlight = false
            }
            return .none

        case let ._flushResolved(conversationId):
            if state.activeConversationId == conversationId {
                state.presentedError = nil
                state.isFlushInFlight = false
            }
            guard let activeConversationId = state.activeConversationId else {
                return .none
            }
            return resumeResponseAfterHistoryIfNeeded(
                state: state,
                conversationId: activeConversationId,
                promptMode: state.promptMode
            )

        case let ._flushPrepared(conversationId, items):
            let promptMode = state.promptMode
            let hasConnectedSession = state.hasConnectedSession
            let isLocalProvider = state.isLocalProvider
            return flushEffect(
                conversationId: conversationId,
                items: items,
                isConnected: hasConnectedSession,
                isLocalProvider: isLocalProvider,
                promptMode: promptMode
            )

        case ._localSubmissionFailed(_):
            state.isFlushInFlight = false
            return .none

        case let ._conversationCreationFailed(conversationId, message):
            if state.activeConversationId == conversationId {
                state.isSending = false
                state.pendingSentMessageId = nil
                state.presentedError = message
                state.isSessionConnected = false
                state.hasRequestedPrimarySync = false
                state.connectionState = .failed
                state.isFlushInFlight = false
                return .cancel(id: CancelID.sessionStream)
            }
            return .none

        case let .setPromptMode(mode):
            state.promptMode = mode
            return .none
        }
    }
}

private extension ChatConversationFeature {
    func cancelEditAndCollectCleanupAttachmentIDs(
        state: inout State,
        draftKey: DraftKey
    ) -> [UUID] {
        let shouldRestoreDraft = state.shouldRestoreDraftOnCancel
        let currentDraftAttachmentIDs = Set((state.drafts[draftKey] ?? .empty).attachments.map(\.id))
        let backupAttachmentIDs = Set(state.editingDraftBackup.attachments.map(\.id))

        if shouldRestoreDraft {
            let draftBackup = state.editingDraftBackup
            state.setComposerDraft(draftBackup, for: draftKey)
        } else {
            state.setDraft("", for: draftKey)
        }

        state.editingMessageId = nil
        state.editingDraftBackup = .empty
        state.shouldRestoreDraftOnCancel = true
        state.presentedError = nil

        if shouldRestoreDraft {
            return Array(currentDraftAttachmentIDs.subtracting(backupAttachmentIDs))
        }
        return Array(currentDraftAttachmentIDs.union(backupAttachmentIDs))
    }
}

private func isTempAfter(
    reference: MessageSnapshot,
    message: TempMessageSnapshot
) -> Bool {
    if message.createdAt != reference.createdAt {
        return message.createdAt > reference.createdAt
    }
    return message.id.uuidString.lowercased() > reference.id.uuidString.lowercased()
}

private enum SendValidationResult: Equatable {
    case accepted
    case rejected(String)
}

private extension ChatConversationFeature {
    func validateUserMessage(
        _ text: String,
        promptMode: PromptMode,
        selectionContext: LlmSelectionContext,
        promptOrchestrator: PromptOrchestrator,
        tokenCounter: TokenCounterClient
    ) async -> SendValidationResult {
        guard let provider = selectionContext.provider else { return .accepted }
        guard provider.kind == .ollama else { return .accepted }

        let params = selectionContext.selection?.params
        guard let promptTokenLimit = promptOrchestrator.resolvedMaxPromptTokens(
            params: params,
            transportPromptTokens: params?.maxPromptTokens ?? 0
        ), promptTokenLimit > 0 else {
            return .accepted
        }

        guard let messageTokens = await tokenCounter.count(text) else {
            return .accepted
        }

        let tokenizer = PromptOrchestratorConfig.TokenCounter { value in
            await tokenCounter.count(value)
        }
        let config = PromptOrchestratorConfig(
            maxPromptTokens: promptTokenLimit,
            tokenizer: tokenizer
        )

        let systemPrompts = promptOrchestrator.makeSystemPrompts(
            mode: promptMode,
            language: "en",
            userCustomPrompt: params?.userCustomPrompt,
            provider: nil
        )
        let systemTokens = await promptOrchestrator.totalTokens(
            for: systemPrompts,
            tokenizer: config.tokenizer
        )
        let totalTokens = systemTokens + messageTokens

        guard totalTokens <= promptTokenLimit else {
            let message = "Message is too long for the selected model (\(totalTokens)/\(promptTokenLimit) tokens). Shorten it and try again."
            return .rejected(message)
        }

        return .accepted
    }
}
