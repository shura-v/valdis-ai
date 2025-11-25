import Foundation
import Logging

extension ServerBackedMessageFacet {
    internal func stage(_ request: ServerBackedMessageStageRequest) async throws {
        let provider = request.provider
        guard provider.conversationAuthority.isServerBacked else {
            throw ServerBackedMessageFacetError.unsupportedAuthority(provider.conversationAuthority)
        }

        let session = await sessionState(for: provider)
        await chatClient.setConversationContext(
            request.conversationID,
            provider,
            session
        )

        let trimmedText = request.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmedText.isEmpty == false else {
            logger.debug(
                "Skipping stage: empty message",
                metadata: ["conversationId": .string(request.conversationID.uuidString)]
            )
            return
        }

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

        let session = await sessionState(for: request.provider)
        await chatClient.setConversationContext(
            request.conversationID,
            request.provider,
            session
        )

        let responseEnvelope = ConversationItemsCreateEvent.ResponseEnvelope(
            response_id: request.responseID,
            reply_to: nil,
            model: request.model,
            params: request.params
        )

        let itemsEvent = ConversationItemsCreateEvent(
            request_id: request.requestID,
            conversation_id: request.conversationID,
            items: request.items,
            create_response: responseEnvelope
        )

        let inferenceTask: Task<LlmResponseResult, Error>
        do {
            logger.info(
                "Dispatching submit request to chat client",
                metadata: conversationMetadata(
                    request.conversationID,
                    extra: [
                        "requestId": uuidMetadata(request.requestID),
                        "responseId": uuidMetadata(request.responseID)
                    ]
                )
            )
            inferenceTask = try await chatClient.submit(itemsEvent)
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
        } catch let error as CancellationError {
            await handleSubmissionCancellation(conversationId: request.conversationID)
            throw error
        } catch let error as ChatClientError {
            switch error {
            case .sessionUnavailable, .sessionNotConnected:
                await handleSessionUnavailable(conversationId: request.conversationID)
            default:
                await handleSubmissionFailure(
                    conversationId: request.conversationID,
                    error: error
                )
            }
            throw error
        } catch {
            await handleSubmissionFailure(
                conversationId: request.conversationID,
                error: error
            )
            throw error
        }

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

    internal func resumeResponse(_ request: ServerBackedResponseResumeRequest) async throws {
        guard request.provider.conversationAuthority.isServerBacked else {
            throw ServerBackedMessageFacetError.unsupportedAuthority(request.provider.conversationAuthority)
        }

        let session = await sessionState(for: request.provider)
        await chatClient.setConversationContext(
            request.conversationID,
            request.provider,
            session
        )

        let responseEvent = ConversationResponseCreateEvent(
            request_id: request.requestID,
            conversation_id: request.conversationID,
            reply_to: request.replyTo,
            response_id: request.responseID,
            model: request.model,
            params: request.params
        )

        let inferenceTask: Task<LlmResponseResult, Error>
        do {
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
            inferenceTask = try await chatClient.resume(responseEvent)
        } catch let error as ChatClientError {
            switch error {
            case .sessionUnavailable, .sessionNotConnected:
                await handleSessionUnavailable(conversationId: request.conversationID)
            default:
                await handleSubmissionFailure(conversationId: request.conversationID, error: error)
            }
            throw error
        } catch {
            await handleSubmissionFailure(conversationId: request.conversationID, error: error)
            throw error
        }

        let trackingRequest = ServerBackedMessageSubmitRequest(
            provider: request.provider,
            conversationID: request.conversationID,
            requestID: request.requestID,
            responseID: request.responseID,
            items: [],
            model: request.model,
            params: request.params
        )
        observeInferenceResult(task: inferenceTask, request: trackingRequest)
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
}
