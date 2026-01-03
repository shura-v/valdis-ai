import Foundation
import Logging

extension ServerBackedMessageFacet {
    internal func stage(_ request: ServerBackedMessageStageRequest) async throws {
        let provider = request.provider
        guard provider.conversationAuthority.isServerBacked else {
            throw ServerBackedMessageFacetError.unsupportedAuthority(provider.conversationAuthority)
        }

        let trimmedText = request.text.trimmingCharacters(in: .whitespacesAndNewlines)

        logger.info(
            "Stage request started",
            metadata: conversationMetadata(
                request.conversationID,
                extra: [
                    "providerId": uuidMetadata(provider.id),
                    "messageId": uuidMetadata(request.messageID),
                    "isNewConversation": boolMetadata(request.isNewConversation),
                    "textLength": .string("\(trimmedText.count)")
                ]
            )
        )

        if request.isNewConversation {
            logger.info(
                "Staging new conversation",
                metadata: conversationMetadata(
                    request.conversationID,
                    extra: [
                        "providerId": uuidMetadata(provider.id),
                        "messageId": uuidMetadata(request.messageID)
                    ]
                )
            )
            let tempConversation = TempConversationSnapshot(
                id: request.conversationID,
                title: nil,
                createdAt: request.createdAt,
                lastActivityAt: request.createdAt,
                state: .idle
            )

            do {
                try await tempHistory.createConversation(tempConversation)
            } catch {
                logger.warning(
                    "Failed to create temp conversation",
                    metadata: [
                        "conversationId": .string(request.conversationID.uuidString),
                        "error": .string(String(describing: error))
                    ]
                )
            }

            do {
                try await conversations.createWithId(
                    request.conversationID,
                    nil,
                    request.createdAt,
                    .idle
                )
            } catch {
                try? await tempHistory.deleteConversation(request.conversationID)
                throw ServerBackedMessageFacetError.conversationCreationFailed(
                    id: request.conversationID,
                    message: String(describing: error)
                )
            }
        }

        let tempMessage = TempMessageSnapshot(
            id: request.messageID,
            conversationId: request.conversationID,
            role: .user,
            origin: request.origin,
            text: trimmedText,
            createdAt: request.createdAt,
            updatedAt: request.createdAt,
            isAcknowledged: false
        )

        do {
            try await tempHistory.createMessage(tempMessage)
        } catch {
            logger.warning(
                "Failed to create temp message",
                metadata: [
                    "conversationId": .string(request.conversationID.uuidString),
                    "messageId": .string(request.messageID.uuidString),
                    "error": .string(String(describing: error))
                ]
            )
        }

        do {
            try await conversations.markActivity(
                request.conversationID,
                request.createdAt
            )
        } catch {
            logger.error(
                "Failed to mark activity",
                metadata: [
                    "conversationId": .string(request.conversationID.uuidString),
                    "error": .string(String(describing: error))
                ]
            )
        }

        if let snapshot = try? await conversations.snapshot(request.conversationID) {
            await emitStateChange(snapshot: snapshot, source: "stage")
        }
    }

    internal func cancelActiveInference(conversationId: UUID) async {
        if let active = activeInferencesByConversation[conversationId] {
            logger.info(
                "Stop inference requested",
                metadata: conversationMetadata(
                    conversationId,
                    extra: ["responseId": uuidMetadata(active.responseID)]
                )
            )
            do {
                try await inferenceSessions.cancelInference(
                    InferenceCancellation(
                        sessionState: active.sessionState,
                        conversationID: conversationId,
                        responseID: active.responseID
                    )
                )
                return
            } catch {
                logger.warning(
                    "Failed to cancel inference; falling back to blind cancel",
                    metadata: conversationMetadata(
                        conversationId,
                        extra: [
                            "responseId": uuidMetadata(active.responseID),
                            "error": .string(String(describing: error))
                        ]
                    )
                )
            }
        } else {
            logger.info(
                "Stop inference requested without tracked response",
                metadata: conversationMetadata(
                    conversationId,
                    extra: ["reason": .string("missing_tracking")]
                )
            )
        }

        await sendBlindCancel(conversationId: conversationId)
    }

    internal func submit(_ request: ServerBackedMessageSubmitRequest) async throws -> ServerBackedMessageSubmitResult {
        guard request.items.isEmpty == false else {
            return ServerBackedMessageSubmitResult(messageIDs: [])
        }

        logger.info(
            "Submit request started",
            metadata: conversationMetadata(
                request.conversationID,
                extra: [
                    "providerId": uuidMetadata(request.provider.id),
                    "requestId": uuidMetadata(request.requestID),
                    "responseId": uuidMetadata(request.responseID),
                    "itemCount": .string("\(request.items.count)")
                ]
            )
        )

        if await realtimeBlocks.isBlockedMessageCreation(request.conversationID) {
            logger.warning(
                "Submit request skipped due to realtime transport block",
                metadata: conversationMetadata(
                    request.conversationID,
                    extra: [
                        "providerId": uuidMetadata(request.provider.id),
                        "requestId": uuidMetadata(request.requestID)
                    ]
                )
            )
            throw InferenceSessionsError.sessionNotConnected(.llm)
        }

        let sessionState: SessionState
        do {
            sessionState = try await resolveSessionState(
                for: request.provider,
                conversationId: request.conversationID
            )
        } catch {
            await handleSessionResolutionError(
                conversationId: request.conversationID,
                error: error
            )
            throw error
        }

        let replyTarget = request.items.last?.id ?? request.requestID
        let inferenceRequest = LlmInferenceRequest(
            conversationID: request.conversationID,
            responseID: request.responseID,
            requestID: request.requestID,
            replyToMessageID: replyTarget,
            items: request.items,
            modelID: request.model,
            params: request.params,
            promptMode: request.promptMode
        )

        let inferenceTask: Task<LlmResponseResult, Error>
        logger.info(
            "Dispatching submit request to inference session",
            metadata: conversationMetadata(
                request.conversationID,
                extra: [
                    "requestId": uuidMetadata(request.requestID),
                    "responseId": uuidMetadata(request.responseID)
                ]
            )
        )
        inferenceTask = Task<LlmResponseResult, Error> { [inferenceSessions] in
            let command = InferenceCommand(
                sessionState: sessionState,
                request: inferenceRequest
            )
            return try await inferenceSessions.runInference(command)
        }
        trackActiveInference(
            conversationId: request.conversationID,
            responseId: request.responseID,
            sessionState: sessionState
        )
        logger.info(
            "Submit request enqueued",
            metadata: conversationMetadata(
                request.conversationID,
                extra: [
                    "requestId": uuidMetadata(request.requestID),
                    "responseId": uuidMetadata(request.responseID)
                ]
            )
        )

        logger.info(
            "Awaiting conversation.updated for streaming state",
            metadata: conversationMetadata(
                request.conversationID,
                extra: [
                    "requestId": uuidMetadata(request.requestID),
                    "responseId": uuidMetadata(request.responseID)
                ]
            )
        )

        observeInferenceResult(
            task: inferenceTask,
            request: request
        )
        logger.info(
            "Inference observation started",
            metadata: conversationMetadata(
                request.conversationID,
                extra: [
                    "responseId": uuidMetadata(request.responseID),
                    "requestId": uuidMetadata(request.requestID)
                ]
            )
        )

        return ServerBackedMessageSubmitResult(
            messageIDs: request.items.map(\.id)
        )
    }

    internal func edit(_ request: ServerBackedMessageEditRequest) async throws {
        let conversationId = request.conversationID
        logger.info(
            "Edit request started",
            metadata: conversationMetadata(
                conversationId,
                extra: [
                    "messageId": uuidMetadata(request.messageID),
                    "requestId": uuidMetadata(request.requestID)
                ]
            )
        )

        try await capabilitySessions.withLlmSession { session, _ in
            guard let transport = await session.transportConnection() else {
                throw ServerBackedMessageFacetError.invalidSubmission("Missing realtime transport")
            }
            let event = ConversationItemUpdateRequestEvent(
                request_id: request.requestID,
                conversation_id: conversationId,
                message_id: request.messageID,
                text: request.text,
                create_response: request.createResponse
            )
            let envelope = try RealtimeEventEnvelope(event)
            let command = TransportCommand(id: request.requestID, payload: .realtime(envelope))
            try await transport.send(command)
        }
    }

    internal func resumeResponse(_ request: ServerBackedResponseResumeRequest) async throws {
        guard request.provider.conversationAuthority.isServerBacked else {
            throw ServerBackedMessageFacetError.unsupportedAuthority(request.provider.conversationAuthority)
        }

        let sessionState: SessionState
        do {
            sessionState = try await resolveSessionState(
                for: request.provider,
                conversationId: request.conversationID
            )
        } catch {
            await handleSessionResolutionError(
                conversationId: request.conversationID,
                error: error
            )
            throw error
        }

        let resumeRequest = LlmResponseResumeRequest(
            conversationID: request.conversationID,
            responseID: request.responseID,
            requestID: request.requestID,
            replyToMessageID: request.replyTo,
            modelID: request.model,
            params: request.params,
            promptMode: request.promptMode
        )

        logger.info(
            "Dispatching resume response",
            metadata: conversationMetadata(
                request.conversationID,
                extra: [
                    "requestId": uuidMetadata(request.requestID),
                    "responseId": uuidMetadata(request.responseID)
                ]
            )
        )
        let inferenceTask: Task<LlmResponseResult, Error> = Task { [inferenceSessions] in
            let command = InferenceResumeCommand(
                sessionState: sessionState,
                request: resumeRequest
            )
            return try await inferenceSessions.resumeInference(command)
        }
        trackActiveInference(
            conversationId: request.conversationID,
            responseId: request.responseID,
            sessionState: sessionState
        )

        let trackingRequest = ServerBackedMessageSubmitRequest(
            provider: request.provider,
            conversationID: request.conversationID,
            requestID: request.requestID,
            responseID: request.responseID,
            items: [],
            model: request.model,
            params: request.params,
            promptMode: request.promptMode
        )
        observeInferenceResult(task: inferenceTask, request: trackingRequest)
    }

    internal func trackActiveInference(
        conversationId: UUID,
        responseId: UUID,
        sessionState: SessionState
    ) {
        activeInferencesByConversation[conversationId] = ActiveInference(
            responseID: responseId,
            sessionState: sessionState
        )
    }

    internal func clearActiveInference(
        conversationId: UUID,
        responseId: UUID?
    ) {
        guard let responseId else {
            activeInferencesByConversation.removeValue(forKey: conversationId)
            return
        }
        guard activeInferencesByConversation[conversationId]?.responseID == responseId else { return }
        activeInferencesByConversation.removeValue(forKey: conversationId)
    }

    internal func handleSubmissionFailure(
        conversationId: UUID,
        error: Error
    ) async {
        logger.error(
            "Failed to submit provider response",
            metadata: [
                "conversationId": .string(conversationId.uuidString),
                "error": .string(String(describing: error))
            ]
        )
        if let snapshot = try? await conversations.snapshot(conversationId) {
            await emitStateChange(snapshot: snapshot, source: "submit_failed")
        }
    }

    internal func handleCompletion(
        conversationId: UUID
    ) async {
        logger.info(
            "Submission completed",
            metadata: conversationMetadata(
                conversationId,
                extra: [:]
            )
        )
        if let snapshot = try? await conversations.snapshot(conversationId) {
            await emitStateChange(snapshot: snapshot, source: "submit_completed")
        }

    }

    internal func handleSubmissionCancellation(conversationId: UUID) async {
        logger.debug(
            "Submission cancelled",
            metadata: ["conversationId": .string(conversationId.uuidString)]
        )
        if let snapshot = try? await conversations.snapshot(conversationId) {
            await emitStateChange(snapshot: snapshot, source: "submit_cancelled")
        }
    }

    internal func handleSessionUnavailable(conversationId: UUID) async {
        logger.debug(
            "Submission deferred: session unavailable",
            metadata: ["conversationId": .string(conversationId.uuidString)]
        )
        if let snapshot = try? await conversations.snapshot(conversationId) {
            await emitStateChange(snapshot: snapshot, source: "session_unavailable")
        }
    }

    internal func submissionErrorMessage(from error: Error) -> String {
        if let localized = (error as? LocalizedError)?.errorDescription?.trimmingCharacters(in: .whitespacesAndNewlines),
           localized.isEmpty == false {
            return localized
        }
        let fallback = String(describing: error).trimmingCharacters(in: .whitespacesAndNewlines)
        return fallback.isEmpty ? "Provider request failed" : fallback
    }

    private func sendBlindCancel(conversationId: UUID) async {
        let logger = self.logger
        let baseMetadata = conversationMetadata(conversationId)
        do {
            try await capabilitySessions.withLlmSession { session, _ in
                guard let transport = await session.transportConnection() else {
                    logger.warning(
                        "Cannot dispatch blind cancel without transport",
                        metadata: baseMetadata.merging(
                            ["reason": .string("missing_transport")]
                        ) { _, new in new }
                    )
                    return
                }
                let requestId = UUID()
                let cancelEvent = ConversationResponseCancelRequestEvent(conversation_id: conversationId)
                let envelope = try RealtimeEventEnvelope(cancelEvent)
                let command = TransportCommand(id: requestId, payload: .realtime(envelope))
                try await transport.send(command)
                logger.info(
                    "Blind cancel dispatched",
                    metadata: baseMetadata.merging(
                        ["requestId": .string(requestId.uuidString.lowercased())]
                    ) { _, new in new }
                )
            }
        } catch {
            logger.warning(
                "Failed to dispatch blind cancel",
                metadata: baseMetadata.merging(
                    ["error": .string(String(describing: error))]
                ) { _, new in new }
            )
        }
    }
}
