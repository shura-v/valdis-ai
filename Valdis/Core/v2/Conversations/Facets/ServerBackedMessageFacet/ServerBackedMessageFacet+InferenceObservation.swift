import Foundation
import Logging

extension ServerBackedMessageFacet {
    internal func startSessionObservation() async {
        guard sessionObservationTask == nil else { return }
        await self.observeSessionStateChanges()
    }

    internal func observeInferenceResult(
        task: Task<AsyncStream<InferenceEvent>, Error>,
        conversationId: UUID,
        responseId: UUID
    ) {
        observersByResponse[responseId]?.cancel()
        let observer = Task<Void, Never> { [weak self] in
            guard let self else { return }
            do {
                let events = try await task.value
                await self.consumeInferenceEvents(
                    events,
                    conversationId: conversationId,
                    responseId: responseId
                )
            } catch is CancellationError {
                await self.handleSubmissionCancellation(conversationId: conversationId)
                await self.clearActiveInference(
                    conversationId: conversationId,
                    responseId: responseId
                )
            } catch {
                await self.handleSubmissionFailure(
                    conversationId: conversationId,
                    error: error
                )
                await self.clearActiveInference(
                    conversationId: conversationId,
                    responseId: responseId
                )
            }
            await self.removeObserver(responseID: responseId)
        }
        observersByResponse[responseId] = observer
    }

    internal func removeObserver(responseID: UUID) {
        observersByResponse.removeValue(forKey: responseID)
    }

    internal func consumeInferenceEvents(
        _ events: AsyncStream<InferenceEvent>,
        conversationId: UUID,
        responseId: UUID
    ) async {
        for await event in events {
            switch event {
            case let .completed(message, completion):
                guard completion.conversationID == conversationId else { return }
                logger.info(
                    "Server inference result received",
                    metadata: conversationMetadata(
                        completion.conversationID,
                        extra: [
                            "messageId": uuidMetadata(message.messageID),
                            "responseId": uuidMetadata(responseId)
                        ]
                    )
                )
                await handleMessageCreated(message)
                do {
                    try await eventEmitter.sendMessageCreated(
                        message.message,
                        conversationId: message.conversationID
                    )
                } catch {
                    logger.error(
                        "Failed to emit conversation.item.added after inference completion",
                        metadata: [
                            "conversationId": .string(message.conversationID.uuidString),
                            "messageId": .string(message.messageID.uuidString),
                            "error": .string(String(describing: error))
                        ]
                    )
                }
                await handleCompletion(
                    conversationId: completion.conversationID
                )
                clearActiveInference(
                    conversationId: completion.conversationID,
                    responseId: responseId
                )
                return

            case let .failed(payload):
                let appError = AppError.from(realtimePayload: payload.error)
                logger.error(
                    "Inference failed",
                    metadata: conversationMetadata(
                        payload.conversationID,
                        extra: [
                            "responseId": uuidMetadata(responseId),
                            "error": .string(appError.userFacingMessage)
                        ]
                    )
                )
                await handleSubmissionFailure(
                    conversationId: payload.conversationID,
                    error: appError
                )
                clearActiveInference(
                    conversationId: payload.conversationID,
                    responseId: responseId
                )
                return

            case let .cancelled(payload):
                guard payload.conversationID == conversationId else { return }
                logger.info(
                    "Inference cancelled",
                    metadata: conversationMetadata(
                        payload.conversationID,
                        extra: [
                            "responseId": uuidMetadata(responseId)
                        ]
                    )
                )
                await handleSubmissionCancellation(conversationId: payload.conversationID)
                clearActiveInference(
                    conversationId: payload.conversationID,
                    responseId: responseId
                )
                return

            case .textDelta, .toolCall:
                continue
            }
        }

        if Task.isCancelled {
            logger.debug(
                "Inference event observation cancelled before terminal event",
                metadata: conversationMetadata(
                    conversationId,
                    extra: ["responseId": uuidMetadata(responseId)]
                )
            )
            clearActiveInference(
                conversationId: conversationId,
                responseId: responseId
            )
            return
        }

        logger.error(
            "Inference event stream ended without terminal event",
            metadata: conversationMetadata(
                conversationId,
                extra: ["responseId": uuidMetadata(responseId)]
            )
        )
        await handleSubmissionFailure(
            conversationId: conversationId,
            error: AppError(code: .inference(.streamEndedEarly))
        )
        clearActiveInference(
            conversationId: conversationId,
            responseId: responseId
        )
    }

    internal func observeSessionStateChanges() async {
        let stream = capabilitySessions.observe(.llm)
        for await state in stream {
            await handleSessionStateChanged(state)
        }
    }

    internal func handleSessionStateChanged(_ state: SessionState) async {
        let previousState = latestSessionState
        latestSessionState = state

        guard let previousState else { return }

        let providerChanged = previousState.provider != state.provider
        let lostConnection = previousState.isConnected && state.isConnected == false
        guard providerChanged || lostConnection else { return }

        activeInferencesByConversation.removeAll()
        for observer in observersByResponse.values {
            observer.cancel()
        }
        observersByResponse.removeAll()
        if providerChanged {
            logger.info(
                "Provider changed; clearing tracked submissions",
                metadata: ["reason": .string("provider_changed")]
            )
        } else if lostConnection {
            logger.info(
                "Session transitioned away from connected; clearing tracked submissions",
                metadata: ["reason": .string("session_transition")]
            )
        }
    }

    internal func resolveSessionState(
        for provider: ProviderSnapshot,
        conversationId: UUID
    ) async throws -> SessionState {
        guard let state = await inferenceSessions.current(.llm) else {
            throw AppError.remoteLlmSessionUnavailable(
                provider: provider,
                phase: .connecting,
                failure: nil
            )
        }

        guard let sessionProvider = state.provider else {
            throw AppError.remoteLlmSessionProviderMismatch(provider: provider)
        }

        guard sessionProvider.id == provider.id else {
            throw AppError.remoteLlmSessionProviderMismatch(provider: provider)
        }

        guard state.phase == .connected else {
            throw AppError.remoteLlmSessionNotConnected(
                provider: provider,
                phase: state.phase,
                failure: state.failure?.appError
            )
        }

        return state
    }

    internal func handleSessionResolutionError(
        conversationId: UUID,
        error: Error
    ) async {
        let appError = AppError.from(error)
        if appError.code.isRecoverableSessionIssue {
            await handleSessionUnavailable(conversationId: conversationId)
            return
        }
        await handleSubmissionFailure(conversationId: conversationId, error: appError)
    }
}
