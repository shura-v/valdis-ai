import Foundation
import Logging

extension ChatCoordinator {
    func setContext(
        conversationID: UUID,
        provider: ProviderSnapshot,
        session: SessionState?
    ) {
        contexts[conversationID] = ConversationContext(
            provider: provider,
            session: session
        )
    }

    func submit(
        itemsEvent: ConversationItemsCreateEvent
    ) async throws -> Task<LlmResponseResult, Error> {
        try Task.checkCancellation()

        guard let responseEnvelope = itemsEvent.create_response else {
            throw ChatCoordinatorError.missingResponseEnvelope(conversationID: itemsEvent.conversation_id)
        }

        guard itemsEvent.items.isEmpty == false else {
            return Task {
                .cancelled(
                    ConversationResponseCancelledEvent(
                        conversationID: itemsEvent.conversation_id,
                        responseID: responseEnvelope.response_id,
                        updatedAt: date()
                    )
                )
            }
        }

        let prompt = composePrompt(from: itemsEvent.items)
        guard prompt.isEmpty == false else {
            return Task {
                .cancelled(
                    ConversationResponseCancelledEvent(
                        conversationID: itemsEvent.conversation_id,
                        responseID: responseEnvelope.response_id,
                        updatedAt: date()
                    )
                )
            }
        }

        guard let context = contexts[itemsEvent.conversation_id] else {
            throw ChatCoordinatorError.missingDescriptor(conversationID: itemsEvent.conversation_id)
        }

        let sessionState = try await resolveSessionState(
            conversationID: itemsEvent.conversation_id,
            context: context
        )

        let replyTarget = responseEnvelope.reply_to ?? itemsEvent.items.last?.id ?? itemsEvent.request_id
        let request = LlmInferenceRequest(
            conversationID: itemsEvent.conversation_id,
            responseID: responseEnvelope.response_id,
            requestID: itemsEvent.request_id,
            replyToMessageID: replyTarget,
            items: itemsEvent.items,
            prompt: prompt,
            modelID: responseEnvelope.model,
            params: responseEnvelope.params
        )

        let active = storeActiveResponse(
            conversationID: itemsEvent.conversation_id,
            responseID: responseEnvelope.response_id,
            provider: context.provider,
            session: sessionState
        )

        let inferenceSessions = self.inferenceSessions
        let conversationID = itemsEvent.conversation_id
        let responseID = responseEnvelope.response_id

        let task = Task<LlmResponseResult, Error> { [weak self] in
            let command = InferenceCommand(
                sessionState: sessionState,
                request: request
            )
            do {
                let result = try await inferenceSessions.runInference(command)
                await self?.clear(conversationID: conversationID, responseID: responseID)
                return result
            } catch {
                await self?.clear(conversationID: conversationID, responseID: responseID)
                throw error
            }
        }

        if var stored = responses[responseEnvelope.response_id] {
            stored.task = task
            responses[responseEnvelope.response_id] = stored
        } else {
            var updated = active
            updated.task = task
            responses[responseEnvelope.response_id] = updated
        }

        return task
    }

    func resume(
        responseEvent: ConversationResponseCreateEvent
    ) async throws -> Task<LlmResponseResult, Error> {
        try Task.checkCancellation()

        guard let context = contexts[responseEvent.conversation_id] else {
            throw ChatCoordinatorError.missingDescriptor(conversationID: responseEvent.conversation_id)
        }

        let sessionState = try await resolveSessionState(
            conversationID: responseEvent.conversation_id,
            context: context
        )

        let resumeRequest = LlmResponseResumeRequest(
            conversationID: responseEvent.conversation_id,
            responseID: responseEvent.response_id,
            requestID: responseEvent.request_id,
            replyToMessageID: responseEvent.reply_to,
            modelID: responseEvent.model,
            params: responseEvent.params
        )

        let active = storeActiveResponse(
            conversationID: responseEvent.conversation_id,
            responseID: responseEvent.response_id,
            provider: context.provider,
            session: sessionState
        )

        let inferenceSessions = self.inferenceSessions
        let conversationID = responseEvent.conversation_id
        let responseID = responseEvent.response_id

        let task = Task<LlmResponseResult, Error> { [weak self] in
            let command = InferenceResumeCommand(
                sessionState: sessionState,
                request: resumeRequest
            )
            do {
                let result = try await inferenceSessions.resumeInference(command)
                await self?.clear(conversationID: conversationID, responseID: responseID)
                return result
            } catch {
                await self?.clear(conversationID: conversationID, responseID: responseID)
                throw error
            }
        }

        if var stored = responses[responseID] {
            stored.task = task
            responses[responseID] = stored
        } else {
            responses[responseID] = ActiveResponse(
                responseID: responseID,
                conversationID: conversationID,
                provider: context.provider,
                session: sessionState,
                task: task,
                isCancelling: active.isCancelling
            )
        }

        return task
    }

    func cancel(
        conversationID: UUID?
    ) async {
        guard
            let conversationID,
            let responseID = activeResponses[conversationID],
            let response = responses[responseID]
        else { return }
        await cancel(response: response)
    }

    func requiresConnection(conversationID: UUID) async -> Bool {
        guard let context = contexts[conversationID] else { return true }

        if let session = context.session,
           let provider = session.provider,
           provider.id == context.provider.id {
            return session.requiresConnection
        }

        return context.provider.requiresConnection
    }

    func reset() {
        contexts.removeAll()
        let pendingResponses = responses
        responses.removeAll()
        activeResponses.removeAll()

        for response in pendingResponses.values {
            response.task?.cancel()
        }
    }
}
