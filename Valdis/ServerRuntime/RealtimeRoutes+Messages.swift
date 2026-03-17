import Foundation
import Logging
import Vapor

extension RealtimeRoutes {
    @MainActor
    func handleConversationResponseCreate(_ event: ConversationResponseCreateEvent, clientId: UUID) async {
        let conversationId = event.conversation_id
        logger.debug(
            "Handling conversation.response.create",
            metadata: [
                "clientId": .string(clientId.uuidString),
                "conversationId": .string(conversationId.uuidString),
                "requestId": .string(event.request_id.uuidString),
                "responseId": .string(event.response_id.uuidString)
            ]
        )

        guard let sessionState = await validateActiveLlmState(
            clientId: clientId,
            eventType: .conversationResponseCreate,
            conversationId: conversationId,
            requestId: event.request_id,
            responseId: event.response_id
        ) else { return }

        let promptMode = event.prompt_mode ?? .text
        let resolvedSelection: (model: String, params: LLMParams?)
        do {
            resolvedSelection = try await resolveRealtimeLlmSelection(
                model: event.model,
                params: event.params,
                sessionState: sessionState
            )
        } catch {
            let appError = AppError.from(error)
            let payload = RealtimeErrorPayload.from(
                appError: appError,
                fallbackDetails: [
                    "conversation_id": conversationId.uuidString,
                    "type": RealtimeEventType.conversationResponseCreate.rawValue
                ]
            )
            logger.error(
                "Failed to resolve LLM selection for conversation.response.create",
                metadata: [
                    "conversationId": .string(conversationId.uuidString),
                    "responseId": .string(event.response_id.uuidString),
                    "error": .string(String(describing: error))
                ]
            )
            await emitError(
                payload.message,
                ws: nil,
                clientId: clientId,
                conversationId: conversationId,
                requestId: event.request_id.uuidString,
                details: payload.details
            )
            return
        }

        let clientToolsSnapshot = await clientToolsSnapshot(for: clientId)
        let request = LocalMessageRequest(
            session: sessionState,
            conversationID: conversationId,
            items: [],
            model: resolvedSelection.model,
            params: resolvedSelection.params,
            source: .realtime,
            replyTo: event.reply_to,
            requestID: event.request_id,
            responseID: event.response_id,
            promptMode: promptMode,
            languageCode: event.language_code,
            voiceGenderHint: event.voice_gender_hint,
            globalSystemPrompt: resolvedGlobalSystemPrompt(event.global_system_prompt),
            toolsEnabled: clientToolsSnapshot.toolsEnabled,
            tools: clientToolsSnapshot.tools,
            useServerTools: clientToolsSnapshot.useServerTools,
            realtimeClientID: clientId,
            clientTools: clientToolsSnapshot.tools
        )

        do {
            try await localMessageFacet.startResponse(request)
        } catch {
            let appError = realtimeRouteAppError(from: error)
            let payload = RealtimeErrorPayload.from(
                appError: appError,
                fallbackDetails: [
                    "conversation_id": conversationId.uuidString,
                    "type": RealtimeEventType.conversationResponseCreate.rawValue
                ]
            )
            logger.error(
                "Failed to start local inference",
                metadata: [
                    "conversationId": .string(conversationId.uuidString),
                    "responseId": .string(event.response_id.uuidString),
                    "error": .string(String(describing: error))
                ]
            )
            await emitError(
                payload.message,
                ws: nil,
                clientId: clientId,
                conversationId: conversationId,
                requestId: event.request_id.uuidString,
                details: payload.details
            )
        }
    }

    internal func handleConversationItemUpdate(
        _ event: ConversationItemUpdateRequestEvent,
        ws: WebSocket,
        clientId: UUID
    ) async throws {
        let conversationId = event.conversation_id
        let messageId = event.message_id
        let requestId = event.request_id
        let trimmedText = event.text.trimmingCharacters(in: .whitespacesAndNewlines)

        guard trimmedText.isEmpty == false else {
            let payload = RealtimeErrorPayload.from(
                appError: AppError(code: .inference(.invalidRequest)),
                fallbackDetails: [
                    "conversation_id": conversationId.uuidString,
                    "message_id": messageId.uuidString,
                    "type": RealtimeEventType.conversationItemUpdateRequest.rawValue,
                    "request_id": requestId.uuidString
                ]
            )
            await emitError(
                payload.message,
                ws: ws,
                clientId: clientId,
                conversationId: conversationId,
                requestId: requestId.uuidString,
                details: payload.details
            )
            return
        }

        let editRequest = LocalMessageEditRequest(
            conversationID: conversationId,
            messageID: messageId,
            text: trimmedText,
            attachmentIDs: event.attachment_ids,
            requestID: requestId
        )
        do {
            try await localMessageFacet.edit(editRequest)
        } catch {
            let appError = realtimeRouteAppError(from: error)
            let payload = RealtimeErrorPayload.from(
                appError: appError,
                fallbackDetails: [
                    "conversation_id": conversationId.uuidString,
                    "message_id": messageId.uuidString,
                    "type": RealtimeEventType.conversationItemUpdateRequest.rawValue,
                    "request_id": requestId.uuidString
                ]
            )
            await emitError(
                payload.message,
                ws: ws,
                clientId: clientId,
                conversationId: conversationId,
                requestId: requestId.uuidString,
                details: payload.details
            )
            return
        }

        if let responseEnvelope = event.create_response {
            guard let sessionState = await validateActiveLlmState(
                clientId: clientId,
                eventType: .conversationItemUpdateRequest,
                conversationId: conversationId,
                requestId: requestId,
                responseId: responseEnvelope.response_id,
                requireConnected: false
            ) else { return }
            await startResponse(
                responseEnvelope,
                conversationId: conversationId,
                requestId: requestId,
                sessionState: sessionState,
                clientId: clientId,
                sourceEventType: .conversationItemUpdateRequest
            )
        }
    }

    func handleConversationResponseCancel(
        _ event: ConversationResponseCancelRequestEvent,
        clientId: UUID
    ) async {
        let conversationId = event.conversation_id
        logger.debug(
            "Handling conversation.response.cancel",
            metadata: [
                "clientId": .string(clientId.uuidString),
                "conversationId": .string(conversationId.uuidString)
            ]
        )
        await localMessageFacet.cancelActiveInference(conversationId)
    }

    @MainActor
    internal func startResponse(
        _ envelope: ConversationResponseEnvelope,
        conversationId: UUID,
        requestId: UUID,
        sessionState: SessionState,
        clientId: UUID,
        sourceEventType: RealtimeEventType
    ) async {
        let promptMode = envelope.prompt_mode ?? .text
        let resolvedSelection: (model: String, params: LLMParams?)
        do {
            resolvedSelection = try await resolveRealtimeLlmSelection(
                model: envelope.model,
                params: envelope.params,
                sessionState: sessionState
            )
        } catch {
            let appError = AppError.from(error)
            let payload = RealtimeErrorPayload.from(
                appError: appError,
                fallbackDetails: [
                    "conversation_id": conversationId.uuidString,
                    "type": sourceEventType.rawValue
                ]
            )
            logger.error(
                "Failed to resolve LLM selection for response start",
                metadata: [
                    "conversationId": .string(conversationId.uuidString),
                    "responseId": .string(envelope.response_id.uuidString),
                    "error": .string(String(describing: error))
                ]
            )
            await emitError(
                payload.message,
                ws: nil,
                clientId: clientId,
                conversationId: conversationId,
                requestId: requestId.uuidString,
                details: payload.details
            )
            return
        }

        let clientToolsSnapshot = await clientToolsSnapshot(for: clientId)
        let request = LocalMessageRequest(
            session: sessionState,
            conversationID: conversationId,
            items: [],
            model: resolvedSelection.model,
            params: resolvedSelection.params,
            source: .realtime,
            replyTo: envelope.reply_to,
            requestID: requestId,
            responseID: envelope.response_id,
            promptMode: promptMode,
            languageCode: envelope.language_code,
            voiceGenderHint: envelope.voice_gender_hint,
            globalSystemPrompt: resolvedGlobalSystemPrompt(envelope.global_system_prompt),
            toolsEnabled: clientToolsSnapshot.toolsEnabled,
            tools: clientToolsSnapshot.tools,
            useServerTools: clientToolsSnapshot.useServerTools,
            realtimeClientID: clientId,
            clientTools: clientToolsSnapshot.tools
        )

        do {
            try await localMessageFacet.startResponse(request)
        } catch {
            let appError = realtimeRouteAppError(from: error)
            let payload = RealtimeErrorPayload.from(
                appError: appError,
                fallbackDetails: [
                    "conversation_id": conversationId.uuidString,
                    "type": sourceEventType.rawValue
                ]
            )
            logger.error(
                "Failed to start local inference from response envelope",
                metadata: [
                    "conversationId": .string(conversationId.uuidString),
                    "responseId": .string(envelope.response_id.uuidString),
                    "error": .string(String(describing: error))
                ]
            )
            await emitError(
                payload.message,
                ws: nil,
                clientId: clientId,
                conversationId: conversationId,
                requestId: requestId.uuidString,
                details: payload.details
            )
        }
    }

    internal func resolveRealtimeLlmSelection(
        model: String?,
        params: LLMParams?,
        sessionState: SessionState
    ) async throws -> (model: String, params: LLMParams?) {
        if let model = model?.nonEmpty {
            return (model, params)
        }

        guard let provider = sessionState.provider else {
            throw AppError.llmCapabilityUnavailable("Missing host LLM provider")
        }

        guard let selection = await capabilitySessionRegistry.currentSelection(.llm),
              selection.instanceId == provider.id,
              let resolvedModel = selection.resourceID.nonEmpty
        else {
            throw AppError.llmCapabilityUnavailable("Server inference settings are unavailable")
        }

        return (resolvedModel, LLMParams.from(data: selection.paramsJSON))
    }

    private func resolvedGlobalSystemPrompt(_ value: String?) -> String {
        if let value {
            return value
        }
        return UserDefaultsService().get(String.self, forKey: .globalSystemPrompt) ?? ""
    }

    private func clientToolsSnapshot(for clientId: UUID) async -> (toolsEnabled: Bool, tools: [ToolDefinitionDTO], useServerTools: Bool) {
        await clientHub.clientToolsSnapshot(for: clientId) ?? (toolsEnabled: false, tools: [], useServerTools: false)
    }

    private func realtimeRouteAppError(from error: Error) -> AppError {
        if let localError = error as? LocalMessageFacetError {
            switch localError {
            case .missingMessageText:
                return AppError(code: .inference(.invalidRequest))
            case .missingModel:
                return AppError(code: .inference(.modelSelectionMissing))
            case .messageNotFound:
                return AppError(code: .inference(.targetMessageNotFound))
            case .invalidRole:
                return AppError(code: .inference(.invalidMessageOperation))
            case .messageOutOfConversation:
                return AppError(code: .inference(.messageConversationMismatch))
            case .sessionUnavailable:
                return AppError(code: .provider(.sessionUnavailable))
            case let .sessionNotConnected(phase):
                return AppError(
                    code: .provider(.sessionNotConnected),
                    details: AppErrorDetails(["session_phase": phase.rawValue])
                )
            case let .serverBackedProvider(kind):
                return AppError(
                    code: .provider(.misconfigured),
                    details: AppErrorDetails(["provider_kind": kind.rawValue])
                )
            }
        }

        return AppError.from(error)
    }
}
