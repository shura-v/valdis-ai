import ComposableArchitecture
import Foundation
import Logging

extension ChatConversationFeature {
    func retryLocalResponse(
        state: State,
        conversationId: UUID,
        promptMode: PromptMode
    ) -> Effect<Action> {
        guard state.historyPhase == .idle else { return .none }
        guard state.isFlushInFlight == false else { return .none }
        guard let providerSnapshot = state.provider,
              providerSnapshot.conversationAuthority.isServerBacked == false else {
            return .none
        }

        return .run { [
            messages,
            chatSelection,
            capabilitySessions,
            capabilityStore,
            localMessageFacet,
            uuid,
            providerSnapshot,
            conversationId,
            appSettings
        ] send in
            do {
                let ordered = try await messages.orderedMessages(conversationId, nil, false)
                guard let replyTo = ordered.last(where: { $0.role == .user })?.id else {
                    retryLogger.debug(
                        "local_retry_skipped_no_user_tail",
                        metadata: ["conversation_id": .string(conversationId.uuidString.lowercased())]
                    )
                    return
                }

                let selectionContext = await chatSelection.llmContext()
                guard let provider = selectionContext.provider else {
                    retryLogger.debug(
                        "local_retry_skipped_missing_provider",
                        metadata: ["conversation_id": .string(conversationId.uuidString.lowercased())]
                    )
                    return
                }

                guard provider.id == providerSnapshot.id else {
                    retryLogger.debug(
                        "local_retry_skipped_descriptor_mismatch",
                        metadata: [
                            "conversation_id": .string(conversationId.uuidString.lowercased()),
                            "expected_provider": .string(providerSnapshot.id.uuidString.lowercased()),
                            "actual_provider": .string(provider.id.uuidString.lowercased())
                        ]
                    )
                    return
                }

                let selection = selectionContext.selection
                let voiceGenderHint = await resolveVoiceGenderHint(
                    capabilityStore: capabilityStore,
                    capabilitySessions: capabilitySessions
                )
                let requestID = uuid.next()
                let responseID = uuid.next()
                let globalSystemPrompt = await MainActor.run {
                    appSettings().withState(\.globalSystemPrompt)
                }

                let request = LocalMessageRequest(
                    conversationID: conversationId,
                    items: [],
                    model: selection?.resourceID,
                    params: selection?.params,
                    source: .ui,
                    replyTo: replyTo,
                    requestID: requestID,
                    responseID: responseID,
                    promptMode: promptMode,
                    voiceGenderHint: voiceGenderHint,
                    globalSystemPrompt: globalSystemPrompt
                )

                try await localMessageFacet.startResponse(request)
            } catch {
                retryLogger.error(
                    "local_retry_failed",
                    metadata: [
                        "conversation_id": .string(conversationId.uuidString.lowercased()),
                        "error": .string(String(describing: error))
                    ]
                )
                let payload = RealtimeErrorPayload(message: userFacingErrorMessage(error))
                await send(.sessionEvent(.error(payload)))
            }
        }
    }

    func resumeResponseAfterHistoryIfNeeded(
        state: State,
        conversationId: UUID,
        promptMode: PromptMode
    ) -> Effect<Action> {
        guard state.historyPhase == .idle else { return .none }
        guard state.isFlushInFlight == false else { return .none }
        guard let providerSnapshot = state.provider,
              providerSnapshot.conversationAuthority.isServerBacked else {
            return .none
        }

        let isSessionConnected = state.hasConnectedSession
        return .run { [
            messages,
            conversations,
            chatSelection,
            capabilitySessions,
            capabilityStore,
            serverBackedMessageFacet,
            uuid,
            providerSnapshot,
            isSessionConnected,
            conversationId,
            appSettings
        ] send in
            if providerSnapshot.requiresConnection && isSessionConnected == false {
                return
            }

            guard Task.isCancelled == false else { return }

            do {
                if let snapshot = try await conversations.snapshot(conversationId) {
                    switch snapshot.state {
                    case .streaming:
                        return
                    case .idle, .error:
                        break
                    }
                }

                let ordered = try await messages.orderedMessages(conversationId, nil, false)
                guard ordered.last?.role == .user else { return }

                let selectionContext = await chatSelection.llmContext()
                guard let provider = selectionContext.provider else {
                    resumeLogger.debug(
                        "history_resume_skipped_missing_provider",
                        metadata: ["conversation_id": .string(conversationId.uuidString.lowercased())]
                    )
                    return
                }

                guard provider.id == providerSnapshot.id else {
                    resumeLogger.debug(
                        "history_resume_skipped_descriptor_mismatch",
                        metadata: [
                            "conversation_id": .string(conversationId.uuidString.lowercased()),
                            "expected_provider": .string(providerSnapshot.id.uuidString.lowercased()),
                            "actual_provider": .string(provider.id.uuidString.lowercased())
                        ]
                    )
                    return
                }

                let selection = selectionContext.selection
                let useMacInferenceSettings = await MainActor.run {
                    usesMacInferenceSettingsForServerBacked()
                }
                let overrides = serverBackedInferenceOverrides(
                    selection: selection,
                    useMacInferenceSettings: useMacInferenceSettings,
                    globalSystemPrompt: await MainActor.run {
                        appSettings().withState(\.globalSystemPrompt)
                    }
                )
                if useMacInferenceSettings == false, overrides.model == nil {
                    resumeLogger.error(
                        "history_resume_missing_model_selection",
                        metadata: ["conversation_id": .string(conversationId.uuidString.lowercased())]
                    )
                    let payload = RealtimeErrorPayload(message: "Missing model selection")
                    await send(.sessionEvent(.error(payload)))
                    return
                }
                let voiceGenderHint = await resolveVoiceGenderHint(
                    capabilityStore: capabilityStore,
                    capabilitySessions: capabilitySessions
                )
                let requestID = uuid.next()
                let responseID = uuid.next()

                let languageCode = await MainActor.run {
                    appSettings().withState { $0.languageCode }
                }
                let resumeRequest = ServerBackedResponseResumeRequest(
                    provider: provider,
                    conversationID: conversationId,
                    requestID: requestID,
                    responseID: responseID,
                    model: overrides.model,
                    params: overrides.params,
                    replyTo: nil,
                    promptMode: promptMode,
                    languageCode: languageCode,
                    voiceGenderHint: voiceGenderHint,
                    globalSystemPrompt: overrides.globalSystemPrompt
                )

                try await serverBackedMessageFacet.resumeResponse(resumeRequest)
            } catch let error as InferenceSessionsError {
                switch error {
                case .sessionUnavailable, .sessionNotConnected:
                    resumeLogger.debug(
                        "history_resume_skipped_session_unavailable",
                        metadata: ["conversation_id": .string(conversationId.uuidString.lowercased())]
                    )
                    return
                default:
                    resumeLogger.error(
                        "history_resume_submit_failed",
                        metadata: [
                            "conversation_id": .string(conversationId.uuidString.lowercased()),
                            "error": .string(String(describing: error))
                        ]
                    )
                    let payload = RealtimeErrorPayload(message: userFacingErrorMessage(error))
                    await send(.sessionEvent(.error(payload)))
                }
            } catch {
                resumeLogger.error(
                    "history_resume_submit_failed",
                    metadata: [
                        "conversation_id": .string(conversationId.uuidString.lowercased()),
                        "error": .string(String(describing: error))
                    ]
                )
                let payload = RealtimeErrorPayload(message: userFacingErrorMessage(error))
                await send(.sessionEvent(.error(payload)))
            }
        }
    }
}
