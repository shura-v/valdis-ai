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
            if snapshot.state == .streaming, state.conversationState != .streaming {
                state.activeToolDisplayNames = []
            }
            state.conversationState = snapshot.state
            return .none

        case let .setActiveConversation(id):
            return activateConversation(id, state: &state, mode: .selection)

        case let .sendText(text, attachmentIDs):
            guard state.isEditing == false else { return .none }
            let normalized = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard normalized.isEmpty == false || attachmentIDs.isEmpty == false else { return .none }
            state.presentedError = nil
            state.presentedAppError = nil
            state.sendValidationState = .validating
            if let provider = state.provider,
               provider.requiresConnection,
               provider.hasConfiguredEndpoint == false {
                return .send(
                    ._sendTextValidationFailed(
                        "Endpoint is not configured. Add a Base URL and try again."
                    )
                )
            }
            let promptMode = state.promptMode

            return .run { [
                chatSelection,
                normalized,
                promptMode,
                promptTemplates,
                tokenCounter,
                appSettings
            ] send in
                let selectionContext = await chatSelection.llmContext()
                let orchestrator = PromptOrchestrator(promptTemplates: promptTemplates)
                let appSettingsSnapshot = await MainActor.run {
                    let settingsStore = appSettings()
                    return (
                        globalSystemPrompt: settingsStore.globalSystemPrompt,
                        useServerInferenceSettings: settingsStore.useMacInferenceSettingsForServerBacked
                    )
                }
                let usesHostPrompt =
                    selectionContext.provider?.conversationAuthority.isServerBacked == true
                    && appSettingsSnapshot.useServerInferenceSettings
                let globalSystemPromptForValidation = usesHostPrompt
                    ? nil
                    : appSettingsSnapshot.globalSystemPrompt
                let validationPrompt = globalSystemPromptForValidation ?? ""
                let validation = await validateUserMessage(
                    normalized,
                    promptMode: promptMode,
                    selectionContext: selectionContext,
                    promptOrchestrator: orchestrator,
                    tokenCounter: tokenCounter,
                    globalSystemPrompt: validationPrompt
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
            state.pendingSendAttachmentIDs = []
            state.presentedError = message
            state.presentedAppError = nil
            return .none

        case .updateDraft,
             .addAttachments,
             .removeAttachment,
             .clearAttachments:
            return .none

        case let .beginEdit(messageId, draftBackup, draft, attachmentIDs):
            _ = draftBackup
            _ = draft
            _ = attachmentIDs
            guard state.editSubmissionPhase == .idle else { return .none }
            guard let conversationId = state.activeConversationId else { return .none }
            state.editingMessage = .init(conversationId: conversationId, messageId: messageId)
            state.presentedError = nil
            state.presentedAppError = nil
            return .none

        case .cancelEdit:
            guard state.editSubmissionPhase == .idle else { return .none }
            state.editingMessage = nil
            state.editSubmissionPhase = .idle
            state.presentedError = nil
            state.presentedAppError = nil
            return .none

        case let .submitEdit(text, attachmentIDs):
            guard state.isEditing else { return .none }
            guard state.editSubmissionPhase == .idle else { return .none }
            let normalized = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard normalized.isEmpty == false || attachmentIDs.isEmpty == false else { return .none }
            state.presentedError = nil
            state.presentedAppError = nil
            state.editSubmissionPhase = .validating
            let promptMode = state.promptMode

            return .run { [
                chatSelection,
                normalized,
                attachmentIDs,
                promptMode,
                promptTemplates,
                tokenCounter,
                appSettings
            ] send in
                let selectionContext = await chatSelection.llmContext()
                let orchestrator = PromptOrchestrator(promptTemplates: promptTemplates)
                let appSettingsSnapshot = await MainActor.run {
                    let settingsStore = appSettings()
                    return (
                        globalSystemPrompt: settingsStore.globalSystemPrompt,
                        useServerInferenceSettings: settingsStore.useMacInferenceSettingsForServerBacked
                    )
                }
                let usesHostPrompt =
                    selectionContext.provider?.conversationAuthority.isServerBacked == true
                    && appSettingsSnapshot.useServerInferenceSettings
                let globalSystemPromptForValidation = usesHostPrompt
                    ? nil
                    : appSettingsSnapshot.globalSystemPrompt
                let validationPrompt = globalSystemPromptForValidation ?? ""
                let validation = await validateUserMessage(
                    normalized,
                    promptMode: promptMode,
                    selectionContext: selectionContext,
                    promptOrchestrator: orchestrator,
                    tokenCounter: tokenCounter,
                    globalSystemPrompt: validationPrompt
                )
                switch validation {
                case .accepted:
                    await send(._editValidated(text: normalized, attachmentIDs: attachmentIDs))
                case let .rejected(message):
                    await send(._editValidationFailed(message))
                }
            }

        case let ._sendTextValidated(normalized):
            state.presentedError = nil
            state.presentedAppError = nil
            state.sendValidationState = .accepted
            let pendingAttachmentIDs = state.pendingSendAttachmentIDs
            state.pendingSendAttachmentIDs = []

            var conversationId = state.activeConversationId
            var createdConversationId: UUID?
            var activationEffect: Effect<Action> = .none

            if conversationId == nil {
                let newId = uuid.next()
                conversationId = newId
                createdConversationId = newId
                activationEffect = activateConversation(
                    newId,
                    state: &state,
                    mode: .createdFromDraft
                )
            }

            guard let conversationId else { return .none }

            var effects: [Effect<Action>] = [activationEffect]
            if let createdConversationId {
                effects.append(.send(.delegate(.activeConversationCreated(createdConversationId))))
            }

            let messageId = uuid.next()
            let now = date()

            if state.provider?.conversationAuthority == .remote {
                state.isSending = true
            }

            let resolvedConversationID = conversationId
            let createdConversationID = createdConversationId
            let timestamp = now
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
                    pendingAttachmentIDs,
                    normalized,
                    uuid,
                    appSettings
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
                        await send(._localOperationFailed(AppError.llmProviderUnavailable(capability: .llm)))
                        return
                    }

                    let selection = selectionContext.selection
                    let globalSystemPrompt = await MainActor.run {
                        appSettings().globalSystemPrompt
                    }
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
                            isNewConversation: createdConversationID != nil,
                            attachmentIDs: pendingAttachmentIDs
                        )

                        do {
                            try await serverBackedMessageFacet.stage(stageRequest)
                            sendLogger.info(
                                "stage_effect_finished",
                                metadata: sendMetadata(
                                    conversationId: resolvedConversationID,
                                    extra: [
                                        "message_id": .string(messageId.uuidString.lowercased())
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
                                        userFacingErrorMessage(error)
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
                        sendLogger.debug(
                            "stage_requesting_history_sync",
                            metadata: sendMetadata(
                                conversationId: resolvedConversationID,
                                extra: ["message_id": .string(messageId.uuidString.lowercased())]
                            )
                        )
                        await send(.requestHistorySyncForResponseCreate)
                        return
                    }

                    let requestID = messageId
                    let responseID = uuid.next()
                    let ingestRequest = LocalMessageRequest(
                        session: nil,
                        conversationID: resolvedConversationID,
                        items: [
                            ConversationInputItem(
                                text: normalized,
                                id: messageId,
                                attachmentIDs: pendingAttachmentIDs
                            )
                        ],
                        model: selection?.resourceID,
                        params: selection?.params,
                        source: .ui,
                        replyTo: messageId,
                        requestID: requestID,
                        responseID: responseID,
                        promptMode: promptMode,
                        voiceGenderHint: voiceGenderHint,
                        globalSystemPrompt: globalSystemPrompt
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
                            voiceGenderHint: voiceGenderHint,
                            globalSystemPrompt: globalSystemPrompt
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
                        await send(._localOperationFailed(AppError.from(error)))
                    }
                }
            )

            return .merge(effects)

        case let ._editValidationFailed(message):
            state.editSubmissionPhase = .idle
            state.presentedError = message
            state.presentedAppError = nil
            return .none

        case let ._editValidated(normalized, attachmentIDs):
            guard let editingMessage = state.editingMessage else {
                state.editSubmissionPhase = .idle
                return .none
            }
            let conversationId = editingMessage.conversationId
            let messageId = editingMessage.messageId
            state.editingMessage = nil
            state.editSubmissionPhase = .requestInFlight
            let providerSnapshot = state.provider
            let isServerBacked = providerSnapshot?.conversationAuthority.isServerBacked ?? false
            let requestId = uuid.next()
            let promptMode = state.promptMode
            state.presentedError = nil
            state.presentedAppError = nil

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
                let globalSystemPrompt = await MainActor.run {
                    appSettings().globalSystemPrompt
                }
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
                        let useMacInferenceSettings = await MainActor.run {
                            usesMacInferenceSettingsForServerBacked()
                        }
                        let overrides = serverBackedInferenceOverrides(
                            selection: selectionContext.selection,
                            useMacInferenceSettings: useMacInferenceSettings,
                            globalSystemPrompt: globalSystemPrompt
                        )
                        if useMacInferenceSettings == false,
                           overrides.model == nil {
                            await send(._editRequestFailed("Missing model selection"))
                            return
                        }
                        let languageCode = await MainActor.run {
                            appSettings().languageCode
                        }
                        let responseEnvelope = ConversationResponseEnvelope(
                            response_id: uuid.next(),
                            reply_to: messageId,
                            model: overrides.model,
                            params: overrides.params,
                            prompt_mode: promptMode,
                            language_code: languageCode,
                            voice_gender_hint: voiceGenderHint,
                            global_system_prompt: overrides.globalSystemPrompt
                        )
                        let request = ServerBackedMessageEditRequest(
                            conversationID: conversationId,
                            messageID: messageId,
                            text: normalized,
                            attachmentIDs: attachmentIDs,
                            requestID: requestId,
                            createResponse: responseEnvelope
                        )
                        try await serverBackedMessageFacet.edit(request)
                    } catch {
                        await send(._editRequestFailed(userFacingErrorMessage(error)))
                        return
                    }
                    await send(._editRequestSucceeded)
                    return
                }

                do {
                    let editRequest = LocalMessageEditRequest(
                        conversationID: conversationId,
                        messageID: messageId,
                        text: normalized,
                        attachmentIDs: attachmentIDs,
                        requestID: requestId
                    )
                    try await localMessageFacet.edit(editRequest)
                } catch {
                    await send(._editRequestFailed(userFacingErrorMessage(error)))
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
                    voiceGenderHint: voiceGenderHint,
                    globalSystemPrompt: globalSystemPrompt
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
                    await send(._editRequestFailed(userFacingErrorMessage(error)))
                    return
                }
                await send(._editRequestSucceeded)
            }

        case ._editRequestSucceeded:
            state.editingMessage = nil
            state.editSubmissionPhase = .idle
            state.presentedError = nil
            state.presentedAppError = nil
            return .none

        case let ._editRequestFailed(message):
            state.editSubmissionPhase = .idle
            state.presentedError = message
            state.presentedAppError = nil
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
            guard state.activeConversationId != nil else { return .none }

            if state.presentedError != nil {
                state.presentedError = nil
                state.presentedAppError = nil
            }
            if state.isLocalProvider {
                return .send(._retryActiveInferenceNoPending)
            }
            return .send(.requestHistorySyncForResponseCreate)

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

        case .requestHistorySyncForResponseCreate:
            guard state.activeConversationId != nil else {
                sendLogger.debug("history_sync_response_create_skipped_no_active_conversation")
                return .none
            }
            state.isSending = true
            state.shouldCreateServerResponseAfterHistorySync = true
            return .send(.requestHistorySync)

        case .requestHistorySync:
            guard let activeConversationId = state.activeConversationId else {
                sendLogger.debug("history_sync_skipped_no_active_conversation")
                return .none
            }
            if state.isLocalProvider {
                sendLogger.debug(
                    "history_sync_skipped_local_provider",
                    metadata: sendMetadata(conversationId: activeConversationId)
                )
                return .none
            }
            if state.historyPhase == .syncing {
                state.hasPendingHistorySyncRequest = true
                sendLogger.debug(
                    "history_sync_deferred_in_flight",
                    metadata: sendMetadata(
                        conversationId: activeConversationId,
                        extra: ["history_phase": state.historyPhase.metadataValue]
                    )
                )
                return .none
            }
            switch state.historyPhase {
            case .idle, .failed:
                break
            case .syncing:
                sendLogger.debug(
                    "history_sync_skipped_phase",
                    metadata: sendMetadata(
                        conversationId: activeConversationId,
                        extra: ["history_phase": state.historyPhase.metadataValue]
                    )
                )
                return .none
            }
            sendLogger.debug(
                "history_sync_requested",
                metadata: sendMetadata(
                    conversationId: activeConversationId
                )
            )
            state.historyPhase = .syncing
            state.hasPendingHistorySyncRequest = false
            return historySyncEffect(conversationId: activeConversationId)

        case .delegate:
            return .none

        case let ._historySyncFinished(conversationId, status):
            guard state.activeConversationId == conversationId else { return .none }
            switch status {
            case .success:
                if state.hasPendingHistorySyncRequest {
                    state.hasPendingHistorySyncRequest = false
                    state.historyPhase = .syncing
                    return historySyncEffect(conversationId: conversationId)
                }
                let shouldCreateResponse = state.shouldCreateServerResponseAfterHistorySync
                state.isSending = false
                state.shouldCreateServerResponseAfterHistorySync = false
                state.historyPhase = .idle
                state.presentedError = nil
                state.presentedAppError = nil
                guard shouldCreateResponse else { return .none }
                return resumeResponseAfterHistoryIfNeeded(
                    state: state,
                    conversationId: conversationId,
                    promptMode: state.promptMode
                )

            case let .failed(error):
                state.isSending = false
                state.shouldCreateServerResponseAfterHistorySync = false
                state.historyPhase = .failed(error.message)
                state.presentedError = error.message
                state.presentedAppError = nil
                state.isFlushInFlight = false
                return .none

            case .skipped:
                state.isSending = false
                state.shouldCreateServerResponseAfterHistorySync = false
                state.historyPhase = .idle
                state.isFlushInFlight = false
                guard let provider = state.provider else { return .none }
                if provider.conversationAuthority.isServerBacked {
                    resumeLogger.debug(
                        "history_sync_skipped_server_provider",
                        metadata: ["provider_id": .string(provider.id.uuidString.lowercased())]
                    )
                }
                return .none
        }

    case let .sessionEvent(event):
        return handleSessionEvent(event, state: &state)

    case let ._toolExecutionStatusUpdated(statuses):
        let activeToolDisplayNames = mergeActiveToolDisplayNames(
            existing: state.activeToolDisplayNames,
            statuses: statuses
        )
        if activeToolDisplayNames != state.activeToolDisplayNames {
            conversationEventLogger.info(
                "active_tool_status_updated",
                metadata: [
                    "conversationId": .string(state.activeConversationId?.uuidString ?? ""),
                    "toolCount": .stringConvertible(activeToolDisplayNames.count),
                    "toolNames": .string(activeToolDisplayNames.joined(separator: ","))
                ]
            )
        }
        state.activeToolDisplayNames = activeToolDisplayNames
        return .none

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
        state.presentedAppError = nil
        return .none

    case let ._conversationCreationFailed(conversationId, message):
        if state.activeConversationId == conversationId {
            state.isSending = false
            state.shouldCreateServerResponseAfterHistorySync = false
            state.presentedError = message
            state.presentedAppError = nil
            state.isSessionConnected = false
            state.hasRequestedPrimarySync = false
            state.connectionState = .failed
            state.isFlushInFlight = false
            return .cancel(id: CancelID.sessionStream)
        }
        return .none

    case let ._localOperationFailed(appError):
        guard state.activeConversationId != nil else { return .none }
        state.isSessionConnected = false
        state.hasRequestedPrimarySync = false
        state.shouldCreateServerResponseAfterHistorySync = false
        state.presentedAppError = appError
        state.presentedError = appError.userFacingMessage
        state.isFlushInFlight = false
        state.connectionState = .failed
        return .none

    case let .setPromptMode(mode):
        state.promptMode = mode
        return .none
        }
    }
}

private enum SendValidationResult: Equatable {
    case accepted
    case rejected(String)
}

private extension ChatConversationFeature {
    enum ConversationActivationMode {
        case selection
        case createdFromDraft
    }

    func activateConversation(
        _ id: UUID?,
        state: inout State,
        mode: ConversationActivationMode
    ) -> Effect<Action> {
        let previousConversationId = state.activeConversationId
        let isSameConversation = previousConversationId == id
        let providerWasNil = state.sessionState?.provider == nil
        let wasConnected = state.hasConnectedSession
        let shouldBootstrap = mode == .selection && id != nil && (
            isSameConversation == false ||
                providerWasNil ||
                wasConnected == false
        )

        if isSameConversation, shouldBootstrap == false {
            guard let id else { return .none }
            return toolExecutionStatusEffect(conversationId: id)
        }

        if id == nil {
            state.isSending = false
            state.shouldCreateServerResponseAfterHistorySync = false
            state.hasPendingHistorySyncRequest = false
        } else if let previousConversationId, previousConversationId != id {
            state.isSending = false
            state.shouldCreateServerResponseAfterHistorySync = false
            state.hasPendingHistorySyncRequest = false
        }

        state.activeConversationId = id
        state.sendValidationState = .idle
        state.pendingSendAttachmentIDs = []
        if id == nil || (shouldBootstrap && providerWasNil) || mode == .createdFromDraft {
            state.hasRequestedPrimarySync = false
        }
        state.isSessionConnected = false
        state.presentedError = nil
        state.presentedAppError = nil
        state.isFlushInFlight = false
        state.historyPhase = .idle
        state.activeToolDisplayNames = []
        if id == nil {
            state.connectionState = .idle
        } else if shouldBootstrap || mode == .createdFromDraft {
            state.connectionState = .connecting
        }

        var effects: [Effect<Action>] = [
            .run { [chatSettings] _ in
                await chatSettings.setActiveConversationId(id)
            }
        ]

        if let previousConversationId {
            effects.append(.cancel(id: CancelID.historySync(previousConversationId)))
            effects.append(.cancel(id: CancelID.toolExecutionStatus(previousConversationId)))
        }

        effects.append(.cancel(id: CancelID.sessionStream))

        if let id, shouldBootstrap {
            if state.shouldSyncHistory {
                state.historyPhase = .syncing
                effects.append(historySyncEffect(conversationId: id))
            }
            effects.append(bootstrapSessionEffect(conversationId: id))
        }
        if mode == .selection, let sessionState = state.sessionState {
            effects.append(.send(.sessionConnectivityChanged(sessionState)))
        }
        if let id {
            effects.append(toolExecutionStatusEffect(conversationId: id))
        }

        return .merge(effects)
    }

    func mergeActiveToolDisplayNames(
        existing: [String],
        statuses: [ToolExecutionStatus]
    ) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for name in existing {
            let normalized = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard normalized.isEmpty == false else { continue }
            guard seen.insert(normalized).inserted else { continue }
            result.append(normalized)
        }
        for name in resolveActiveToolDisplayNames(statuses) {
            guard seen.insert(name).inserted else { continue }
            result.append(name)
        }
        return result
    }

    func resolveActiveToolDisplayNames(_ statuses: [ToolExecutionStatus]) -> [String] {
        var seen = Set<String>()
        return statuses
            .sorted { $0.startedAt < $1.startedAt }
            .compactMap { status in
                let name = status.displayName.nonEmpty ?? status.toolName
                guard seen.insert(name).inserted else { return nil }
                return name
            }
    }

    func validateUserMessage(
        _ text: String,
        promptMode: PromptMode,
        selectionContext: LlmSelectionContext,
        promptOrchestrator: PromptOrchestrator,
        tokenCounter: TokenCounterClient,
        globalSystemPrompt: String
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
            globalSystemPrompt: globalSystemPrompt,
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
