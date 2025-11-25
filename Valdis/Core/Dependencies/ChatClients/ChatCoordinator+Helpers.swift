import Foundation
import Logging

extension ChatCoordinator {
    internal func composePrompt(from items: [ConversationItemsCreateEvent.Item]) -> String {
        items
            .map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.isEmpty == false }
            .joined(separator: "\n\n")
    }

    internal func clear(conversationID: UUID, responseID: UUID) {
        guard responses.removeValue(forKey: responseID) != nil else {
            if let stored = activeResponses[conversationID], stored == responseID {
                activeResponses.removeValue(forKey: conversationID)
            }
            return
        }

        if let stored = activeResponses[conversationID], stored == responseID {
            activeResponses.removeValue(forKey: conversationID)
        }

    }

    internal func activeResponse(for conversationID: UUID) -> ActiveResponse? {
        guard let responseID = activeResponses[conversationID] else { return nil }
        return responses[responseID]
    }

    internal func cancel(response: ActiveResponse) async {
        let conversationID = response.conversationID
        guard let trackedResponseID = activeResponses[conversationID],
              trackedResponseID == response.responseID else {
            return
        }

        if responses[response.responseID]?.isCancelling == true {
            return
        }

        var stored = response
        stored.isCancelling = true
        stored.task?.cancel()
        responses[response.responseID] = stored

        do {
            let sessionState = try await resolveSessionState(for: response)
            let cancellation = InferenceCancellation(
                sessionState: sessionState,
                conversationID: conversationID,
                responseID: response.responseID
            )
            try await inferenceSessions.cancelInference(cancellation)
        } catch {
            logger.error(
                "Failed to cancel response",
                metadata: [
                    "conversationId": .string(conversationID.uuidString),
                    "responseId": .string(response.responseID.uuidString),
                    "error": .string(String(describing: error))
                ]
            )
        }
    }

    internal func resolveSessionState(
        conversationID: UUID,
        context: ConversationContext
    ) async throws -> SessionState {
        if let session = context.session {
            try validate(session: session, provider: context.provider, conversationID: conversationID)
            return session
        }

        guard let state = await capabilitySessions.current(.llm) else {
            throw ChatCoordinatorError.sessionUnavailable(conversationID: conversationID)
        }

        try validate(session: state, provider: context.provider, conversationID: conversationID)
        contexts[conversationID]?.session = state
        return state
    }

    internal func resolveSessionState(for response: ActiveResponse) async throws -> SessionState {
        if let session = response.session {
            return session
        }

        guard let state = await capabilitySessions.current(.llm) else {
            throw ChatCoordinatorError.sessionUnavailable(conversationID: response.conversationID)
        }
        try validate(session: state, provider: response.provider, conversationID: response.conversationID)
        contexts[response.conversationID]?.session = state
        responses[response.responseID]?.session = state
        return state
    }

    internal func validate(
        session: SessionState,
        provider: ProviderSnapshot,
        conversationID: UUID
    ) throws {
        guard let sessionProvider = session.provider else {
            throw ChatCoordinatorError.sessionUnavailable(conversationID: conversationID)
        }

        guard sessionProvider.id == provider.id else {
            throw ChatCoordinatorError.providerMismatch(
                conversationID: conversationID,
                expected: provider.id,
                actual: sessionProvider.id
            )
        }

        guard session.phase == .connected else {
            throw ChatCoordinatorError.sessionNotConnected(conversationID: conversationID)
        }
    }

    internal func storeActiveResponse(
        conversationID: UUID,
        responseID: UUID,
        provider: ProviderSnapshot,
        session: SessionState?
    ) -> ActiveResponse {
        if let existingId = activeResponses[conversationID],
           let existing = responses[existingId] {
            Task {
                await cancel(response: existing)
            }
        }

        let response = ActiveResponse(
            responseID: responseID,
            conversationID: conversationID,
            provider: provider,
            session: session,
            task: nil
        )

        activeResponses[conversationID] = responseID
        responses[responseID] = response
        return response
    }

    internal func date() -> Date { Date() }
}
