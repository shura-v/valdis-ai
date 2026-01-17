import Foundation
import Logging

extension ServerBackedMessageFacet {
    internal func startSessionObservation() async {
        guard sessionObservationTask == nil else { return }
        await self.observeSessionStateChanges()
    }

    internal func observeInferenceResult(
        task: Task<LlmResponseResult, Error>,
        request: ServerBackedMessageSubmitRequest
    ) {
        observersByResponse[request.responseID]?.cancel()
        let observer = Task<Void, Never> { [weak self] in
            guard let self else { return }
            do {
                let result = try await task.value
                await self.handleInferenceResult(result, request: request)
            } catch is CancellationError {
                await self.handleSubmissionCancellation(conversationId: request.conversationID)
                await self.clearActiveInference(
                    conversationId: request.conversationID,
                    responseId: request.responseID
                )
            } catch {
                await self.handleSubmissionFailure(
                    conversationId: request.conversationID,
                    error: error
                )
                await self.clearActiveInference(
                    conversationId: request.conversationID,
                    responseId: request.responseID
                )
            }
            await self.removeObserver(responseID: request.responseID)
        }
        observersByResponse[request.responseID] = observer
    }

    internal func removeObserver(responseID: UUID) {
        observersByResponse.removeValue(forKey: responseID)
    }

    internal func handleInferenceResult(
        _ result: LlmResponseResult,
        request: ServerBackedMessageSubmitRequest
    ) async {
        switch result {
        case let .completed(message, completion):
            guard completion.conversationID == request.conversationID else { return }
            logger.info(
                "Server inference result received",
                metadata: conversationMetadata(
                    completion.conversationID,
                    extra: [
                        "messageId": uuidMetadata(message.messageID),
                        "responseId": uuidMetadata(request.responseID)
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
                responseId: request.responseID
            )

        case let .failed(payload):
            logger.error(
                "Inference failed",
                metadata: conversationMetadata(
                    payload.conversationID,
                    extra: [
                        "responseId": uuidMetadata(request.responseID),
                        "error": .string(payload.error.message)
                    ]
                )
            )
            await handleSubmissionFailure(
                conversationId: payload.conversationID,
                error: RemoteInferenceError(message: payload.error.message)
            )
            clearActiveInference(
                conversationId: payload.conversationID,
                responseId: request.responseID
            )

        case let .cancelled(payload):
            guard payload.conversationID == request.conversationID else { return }
            logger.info(
                "Inference cancelled",
                metadata: conversationMetadata(
                    payload.conversationID,
                    extra: [
                        "responseId": uuidMetadata(request.responseID)
                    ]
                )
            )
            await handleSubmissionCancellation(conversationId: payload.conversationID)
            clearActiveInference(
                conversationId: payload.conversationID,
                responseId: request.responseID
            )
        }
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
            throw InferenceSessionsError.sessionUnavailable(.llm)
        }

        guard let sessionProvider = state.provider else {
            throw InferenceSessionsError.providerUnavailable(.llm)
        }

        guard sessionProvider.id == provider.id else {
            throw InferenceSessionsError.providerUnavailable(.llm)
        }

        guard state.phase == .connected else {
            throw InferenceSessionsError.sessionNotConnected(.llm)
        }

        return state
    }

    internal func handleSessionResolutionError(
        conversationId: UUID,
        error: Error
    ) async {
        guard let inferenceError = error as? InferenceSessionsError else {
            await handleSubmissionFailure(conversationId: conversationId, error: error)
            return
        }

        switch inferenceError {
        case .sessionUnavailable, .sessionNotConnected:
            await handleSessionUnavailable(conversationId: conversationId)
        case .providerUnavailable, .unsupportedCapability:
            await handleSubmissionFailure(conversationId: conversationId, error: inferenceError)
        }
    }
}
