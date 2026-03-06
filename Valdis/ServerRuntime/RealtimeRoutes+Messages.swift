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
            logger.error(
                "Failed to resolve LLM selection for conversation.response.create",
                metadata: [
                    "conversationId": .string(conversationId.uuidString),
                    "responseId": .string(event.response_id.uuidString),
                    "error": .string(String(describing: error))
                ]
            )
            await emitError(
                error.localizedDescription,
                ws: nil,
                clientId: clientId,
                conversationId: conversationId,
                details: [
                    "conversation_id": conversationId.uuidString,
                    "type": RealtimeEventType.conversationResponseCreate.rawValue
                ]
            )
            return
        }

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
            voiceGenderHint: event.voice_gender_hint
        )

        do {
            try await localMessageFacet.startResponse(request)
        } catch {
            logger.error(
                "Failed to start local inference",
                metadata: [
                    "conversationId": .string(conversationId.uuidString),
                    "responseId": .string(event.response_id.uuidString),
                    "error": .string(String(describing: error))
                ]
            )
            await emitError(
                error.localizedDescription,
                ws: nil,
                clientId: clientId,
                conversationId: conversationId,
                details: [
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
                "Message text is required",
                ws: ws,
                clientId: clientId,
                conversationId: conversationId,
                details: [
                    "conversation_id": conversationId.uuidString,
                    "message_id": messageId.uuidString,
                    "type": RealtimeEventType.conversationItemUpdateRequest.rawValue,
                    "request_id": requestId.uuidString
                ]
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
            await emitError(
                error.localizedDescription,
                ws: ws,
                clientId: clientId,
                conversationId: conversationId,
                details: [
                    "conversation_id": conversationId.uuidString,
                    "message_id": messageId.uuidString,
                    "type": RealtimeEventType.conversationItemUpdateRequest.rawValue,
                    "request_id": requestId.uuidString
                ]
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
            let responseEvent = ConversationItemsCreateEvent(
                request_id: requestId,
                conversation_id: conversationId,
                items: [],
                create_response: responseEnvelope
            )
            await startResponse(
                responseEnvelope,
                for: responseEvent,
                sessionState: sessionState,
                clientId: clientId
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
    func handleConversationItemsCreate(_ event: ConversationItemsCreateEvent, clientId: UUID) async {
        let conversationId = event.conversation_id
        logger.debug(
            "Handling conversation.items.create",
            metadata: [
                "clientId": .string(clientId.uuidString),
                "conversationId": .string(conversationId.uuidString),
                "itemCount": .stringConvertible(event.items.count),
                "requestId": .string(event.request_id.uuidString)
            ]
        )

        guard let resolvedEvent = mergeItemChunks(event, clientId: clientId) else {
            return
        }

        guard let sessionState = await capabilitySessions.current(.llm) else {
            await emitSessionError(
                .notSelected,
                clientId: clientId,
                conversationId: resolvedEvent.conversation_id,
                eventType: .conversationItemsCreate,
                requestId: resolvedEvent.request_id,
                responseId: nil
            )
            return
        }

        guard let provider = sessionState.provider else {
            await emitSessionError(
                .notSelected,
                clientId: clientId,
                conversationId: resolvedEvent.conversation_id,
                eventType: .conversationItemsCreate,
                requestId: resolvedEvent.request_id,
                responseId: nil
            )
            return
        }

        if provider.conversationAuthority.isServerBacked {
            await emitSessionError(
                .serverBackedProvider(provider.providerKind),
                clientId: clientId,
                conversationId: resolvedEvent.conversation_id,
                eventType: .conversationItemsCreate,
                requestId: resolvedEvent.request_id,
                responseId: nil
            )
            return
        }

        if sessionState.phase == .failed {
            await emitSessionError(
                .notReady(sessionState.phase),
                clientId: clientId,
                conversationId: resolvedEvent.conversation_id,
                eventType: .conversationItemsCreate,
                requestId: resolvedEvent.request_id,
                responseId: nil
            )
            return
        }

        let request = LocalMessageRequest(
            session: sessionState,
            conversationID: resolvedEvent.conversation_id,
            items: resolvedEvent.items,
            model: nil,
            params: nil,
            source: .realtime,
            requestID: resolvedEvent.request_id,
            responseID: nil,
            promptMode: resolvedEvent.create_response?.prompt_mode ?? .text,
            voiceGenderHint: resolvedEvent.create_response?.voice_gender_hint
        )

        do {
            try await localMessageFacet.ingest(request)
        } catch {
            logger.error(
                "Local facet failed",
                metadata: [
                    "conversationId": .string(resolvedEvent.conversation_id.uuidString),
                    "error": .string(String(describing: error))
                ]
            )
            await emitError(
                error.localizedDescription,
                ws: nil,
                clientId: clientId,
                conversationId: resolvedEvent.conversation_id,
                details: [
                    "conversation_id": resolvedEvent.conversation_id.uuidString,
                    "type": RealtimeEventType.conversationItemsCreate.rawValue
                ]
            )
            return
        }

        guard let responseEnvelope = resolvedEvent.create_response else {
            logger.info(
                "conversation.items.create missing create_response payload",
                metadata: [
                    "clientId": .string(clientId.uuidString),
                    "conversationId": .string(resolvedEvent.conversation_id.uuidString),
                    "requestId": .string(resolvedEvent.request_id.uuidString)
                ]
            )
            return
        }

        await startResponse(
            responseEnvelope,
            for: resolvedEvent,
            sessionState: sessionState,
            clientId: clientId
        )
    }

    @MainActor
    internal func mergeItemChunks(
        _ event: ConversationItemsCreateEvent,
        clientId: UUID
    ) -> ConversationItemsCreateEvent? {
        let requestID = event.request_id
        let conversationID = event.conversation_id
        let isChunked = event.has_more || pendingItemChunks[requestID] != nil

        guard isChunked else { return event }

        if let pending = pendingItemChunks[requestID], pending.conversationID != conversationID {
            logger.error(
                "conversation.items.create chunk conversation mismatch",
                metadata: [
                    "clientId": .string(clientId.uuidString),
                    "conversationId": .string(conversationID.uuidString),
                    "pendingConversationId": .string(pending.conversationID.uuidString),
                    "requestId": .string(requestID.uuidString)
                ]
            )
            pendingItemChunks.removeValue(forKey: requestID)
            return nil
        }

        var pending = pendingItemChunks[requestID] ?? ConversationItemsChunk(
            conversationID: conversationID,
            items: [],
            response: nil
        )
        pending.items.append(contentsOf: event.items)
        if let response = event.create_response {
            pending.response = response
        }

        if event.has_more {
            pendingItemChunks[requestID] = pending
            return nil
        }

        pendingItemChunks.removeValue(forKey: requestID)

        return ConversationItemsCreateEvent(
            request_id: requestID,
            conversation_id: conversationID,
            items: pending.items,
            create_response: pending.response ?? event.create_response
        )
    }

    @MainActor
    internal func startResponse(
        _ envelope: ConversationItemsCreateEvent.ResponseEnvelope,
        for event: ConversationItemsCreateEvent,
        sessionState: SessionState,
        clientId: UUID
    ) async {
        let conversationId = event.conversation_id
        let promptMode = envelope.prompt_mode ?? .text
        let resolvedSelection: (model: String, params: LLMParams?)
        do {
            resolvedSelection = try await resolveRealtimeLlmSelection(
                model: envelope.model,
                params: envelope.params,
                sessionState: sessionState
            )
        } catch {
            logger.error(
                "Failed to resolve LLM selection for conversation.items.create",
                metadata: [
                    "conversationId": .string(conversationId.uuidString),
                    "responseId": .string(envelope.response_id.uuidString),
                    "error": .string(String(describing: error))
                ]
            )
            await emitError(
                error.localizedDescription,
                ws: nil,
                clientId: clientId,
                conversationId: conversationId,
                details: [
                    "conversation_id": conversationId.uuidString,
                    "type": RealtimeEventType.conversationItemsCreate.rawValue
                ]
            )
            return
        }

        let request = LocalMessageRequest(
            session: sessionState,
            conversationID: conversationId,
            items: [],
            model: resolvedSelection.model,
            params: resolvedSelection.params,
            source: .realtime,
            replyTo: envelope.reply_to,
            requestID: event.request_id,
            responseID: envelope.response_id,
            promptMode: promptMode,
            languageCode: envelope.language_code,
            voiceGenderHint: envelope.voice_gender_hint
        )

        do {
            try await localMessageFacet.startResponse(request)
        } catch {
            logger.error(
                "Failed to start local inference from conversation.items.create",
                metadata: [
                    "conversationId": .string(conversationId.uuidString),
                    "responseId": .string(envelope.response_id.uuidString),
                    "error": .string(String(describing: error))
                ]
            )
            await emitError(
                error.localizedDescription,
                ws: nil,
                clientId: clientId,
                conversationId: conversationId,
                details: [
                    "conversation_id": conversationId.uuidString,
                    "type": RealtimeEventType.conversationItemsCreate.rawValue
                ]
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
            throw ProviderError.operationFailed("Missing host LLM provider")
        }

        guard let selection = await capabilitySessionRegistry.currentSelection(.llm),
              selection.instanceId == provider.id,
              let resolvedModel = selection.resourceID.nonEmpty
        else {
            throw ProviderError.operationFailed("Server inference settings are unavailable")
        }

        return (resolvedModel, LLMParams.from(data: selection.paramsJSON))
    }
}

internal struct ConversationItemsChunk: Sendable {
    var conversationID: UUID
    var items: [ConversationItemsCreateEvent.Item]
    var response: ConversationItemsCreateEvent.ResponseEnvelope?
}
