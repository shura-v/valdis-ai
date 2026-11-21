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
            logger.error(
                "Failed to resolve LLM selection for conversation.response.create",
                metadata: [
                    "conversationId": .string(conversationId.uuidString),
                    "responseId": .string(event.response_id.uuidString),
                    "error": .string(String(describing: error))
                ]
            )
            await emitError(
                appError,
                ws: nil,
                clientId: clientId,
                conversationId: conversationId,
                requestId: event.request_id.uuidString,
                fallbackDetails: [
                    "conversation_id": conversationId.uuidString,
                    "type": RealtimeEventType.conversationResponseCreate.rawValue
                ]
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
            tools: clientToolsSnapshot.tools,
            useServerTools: clientToolsSnapshot.useServerTools,
            realtimeClientID: clientId,
            clientTools: clientToolsSnapshot.tools
        )

        do {
            try await localMessageFacet.startResponse(request)
        } catch {
            let appError = realtimeRouteAppError(from: error)
            logger.error(
                "Failed to start local inference",
                metadata: [
                    "conversationId": .string(conversationId.uuidString),
                    "responseId": .string(event.response_id.uuidString),
                    "error": .string(String(describing: error))
                ]
            )
            await emitError(
                appError,
                ws: nil,
                clientId: clientId,
                conversationId: conversationId,
                requestId: event.request_id.uuidString,
                fallbackDetails: [
                    "conversation_id": conversationId.uuidString,
                    "type": RealtimeEventType.conversationResponseCreate.rawValue
                ]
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
            await emitError(
                AppError(code: .inference(.invalidRequest)),
                ws: ws,
                clientId: clientId,
                conversationId: conversationId,
                requestId: requestId.uuidString,
                fallbackDetails: [
                    "conversation_id": conversationId.uuidString,
                    "message_id": messageId.uuidString,
                    "type": RealtimeEventType.conversationItemUpdateRequest.rawValue,
                    "request_id": requestId.uuidString
                ]
            )
            return
        }

        let responseRequest: LocalMessageRequest?
        if let envelope = event.create_response {
            guard let request = await prepareEditResponse(
                envelope, conversationId: conversationId, requestId: requestId, clientId: clientId
            ) else { return }
            responseRequest = request
        } else {
            responseRequest = nil
        }

        let editRequest = LocalMessageEditRequest(
            conversationID: conversationId,
            messageID: messageId,
            text: trimmedText,
            attachmentIDs: event.attachment_ids,
            requestID: requestId,
            expectedProvider: responseRequest?.session?.provider
        )
        do {
            try await localMessageFacet.edit(editRequest)
        } catch {
            let appError = realtimeRouteAppError(from: error)
            await emitError(
                appError,
                ws: ws,
                clientId: clientId,
                conversationId: conversationId,
                requestId: requestId.uuidString,
                fallbackDetails: [
                    "conversation_id": conversationId.uuidString,
                    "message_id": messageId.uuidString,
                    "type": RealtimeEventType.conversationItemUpdateRequest.rawValue,
                    "request_id": requestId.uuidString
                ]
            )
            return
        }

        guard let responseRequest else { return }
        do {
            try await localMessageFacet.startResponse(responseRequest)
        } catch {
            logger.error(
                "Failed to start local inference from response envelope",
                metadata: [
                    "conversationId": .string(conversationId.uuidString),
                    "responseId": .string(responseRequest.responseID?.uuidString ?? ""),
                    "error": .string(String(describing: error))
                ]
            )
            await emitError(
                realtimeRouteAppError(from: error),
                ws: nil,
                clientId: clientId,
                conversationId: conversationId,
                requestId: requestId.uuidString,
                fallbackDetails: [
                    "conversation_id": conversationId.uuidString,
                    "type": RealtimeEventType.conversationItemUpdateRequest.rawValue
                ]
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
    private func prepareEditResponse(
        _ envelope: ConversationResponseEnvelope,
        conversationId: UUID,
        requestId: UUID,
        clientId: UUID
    ) async -> LocalMessageRequest? {
        guard let sessionState = await validateActiveLlmState(
            clientId: clientId,
            eventType: .conversationItemUpdateRequest,
            conversationId: conversationId,
            requestId: requestId,
            responseId: envelope.response_id,
            requireConnected: true
        ) else { return nil }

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
            logger.error(
                "Failed to resolve LLM selection for response start",
                metadata: [
                    "conversationId": .string(conversationId.uuidString),
                    "responseId": .string(envelope.response_id.uuidString),
                    "error": .string(String(describing: error))
                ]
            )
            await emitError(
                appError,
                ws: nil,
                clientId: clientId,
                conversationId: conversationId,
                requestId: requestId.uuidString,
                fallbackDetails: [
                    "conversation_id": conversationId.uuidString,
                    "type": RealtimeEventType.conversationItemUpdateRequest.rawValue
                ]
            )
            return nil
        }

        let clientToolsSnapshot = await clientToolsSnapshot(for: clientId)
        return LocalMessageRequest(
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
            tools: clientToolsSnapshot.tools,
            useServerTools: clientToolsSnapshot.useServerTools,
            realtimeClientID: clientId,
            clientTools: clientToolsSnapshot.tools
        )
    }

    internal func resolveRealtimeLlmSelection(
        model: String?,
        params: LLMParams?,
        sessionState: SessionState
    ) async throws -> (model: String, params: LLMParams?) {
        if let model = model?.nonEmpty {
            guard model.nonBlank != nil else { throw AppError(code: .inference(.modelSelectionMissing)) }
            return (model, params)
        }

        guard let provider = sessionState.provider else {
            throw AppError.llmCapabilityUnavailable("Missing host LLM provider")
        }

        guard let selection = await capabilitySessionRegistry.currentSelection(.llm),
              selection.instanceId == provider.id, selection.resourceID.nonBlank != nil else {
            throw AppError(code: .inference(.modelSelectionMissing))
        }

        return (selection.resourceID, LLMParams.from(data: selection.paramsJSON))
    }

    private func resolvedGlobalSystemPrompt(_ value: String?) -> String {
        if let value {
            return value
        }
        return UserDefaultsService().get(String.self, forKey: .globalSystemPrompt) ?? ""
    }

    private func clientToolsSnapshot(for clientId: UUID) async -> (tools: [ToolDefinitionDTO], useServerTools: Bool) {
        await clientHub.clientToolsSnapshot(for: clientId) ?? (tools: [], useServerTools: false)
    }

    private func realtimeRouteAppError(from error: Error) -> AppError {
        if let appError = error as? AppError {
            return appError
        }

        return AppError.from(error)
    }
}
