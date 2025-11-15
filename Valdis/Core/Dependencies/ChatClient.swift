import ComposableArchitecture
import Dependencies
import Foundation
import Logging
import XCTestDynamicOverlay

struct ChatClient: Sendable {
    var setConversationContext: @Sendable (
        _ conversationID: UUID,
        _ provider: ProviderSnapshot,
        _ session: SessionState?
    ) async -> Void

    var submit: @Sendable (
        _ itemsEvent: ConversationItemsCreateEvent
    ) async throws -> Task<LlmResponseResult, Error>

    var resume: @Sendable (
        _ responseEvent: ConversationResponseCreateEvent
    ) async throws -> Task<LlmResponseResult, Error>

    var cancelActive: @Sendable (
        _ conversationID: UUID?
    ) async -> Void

    var requiresConnection: @Sendable (_ conversationID: UUID) async -> Bool

    var reset: @Sendable () async -> Void
}

enum ChatClientError: Error, Equatable {
    case sessionUnavailable(conversationID: UUID)
    case missingContext(conversationID: UUID)
    case missingResponseEnvelope(conversationID: UUID)
    case missingCorrelation(messageID: UUID)
    case providerMismatch(conversationID: UUID, expectedProvider: UUID, actualProvider: UUID)
    case sessionNotConnected(conversationID: UUID)
}

extension ChatClient {
    static let unimplemented = Self(
        setConversationContext: { _, _, _ in
            XCTFail("ChatClient.setConversationContext is unimplemented")
        },
        submit: { _ in
            XCTFail("ChatClient.submit is unimplemented")
            return Task<LlmResponseResult, Error> {
                throw CancellationError()
            }
        },
        resume: { _ in
            XCTFail("ChatClient.resume is unimplemented")
            return Task<LlmResponseResult, Error> {
                throw CancellationError()
            }
        },
        cancelActive: { _ in
            XCTFail("ChatClient.cancelActive is unimplemented")
        },
        requiresConnection: { _ in
            XCTFail("ChatClient.requiresConnection is unimplemented")
            return true
        },
        reset: {
            XCTFail("ChatClient.reset is unimplemented")
        }
    )
}

extension ChatClient {
    static let testValue = Self(
        setConversationContext: { _, _, _ in },
        submit: { _ in
            Task {
                .cancelled(
                    ConversationResponseCancelledEvent(
                        conversationID: UUID(),
                        responseID: UUID(),
                        updatedAt: Date()
                    )
                )
            }
        },
        resume: { _ in
            Task {
                .cancelled(
                    ConversationResponseCancelledEvent(
                        conversationID: UUID(),
                        responseID: UUID(),
                        updatedAt: Date()
                    )
                )
            }
        },
        cancelActive: { _ in },
        requiresConnection: { _ in false },
        reset: {}
    )
}

extension ChatClient {
    static func live(
        capabilitySessions: CapabilitySessionsClient,
        inferenceSessions: InferenceSessionsClient = .noop
    ) -> Self {
        let coordinator = ChatCoordinator(
            capabilitySessions: capabilitySessions,
            inferenceSessions: inferenceSessions
        )

        return Self(
            setConversationContext: { conversationID, provider, session in
                await coordinator.setContext(
                    conversationID: conversationID,
                    provider: provider,
                    session: session
                )
            },
            submit: { itemsEvent in
                do {
                    return try await coordinator.submit(
                        itemsEvent: itemsEvent
                    )
                } catch let error as ChatCoordinator.ChatCoordinatorError {
                    throw ChatClientError(error)
                } catch let error as InferenceSessionsError {
                    throw ChatClientError(error, conversationID: itemsEvent.conversation_id)
                }
            },
            resume: { responseEvent in
                do {
                    return try await coordinator.resume(
                        responseEvent: responseEvent
                    )
                } catch let error as ChatCoordinator.ChatCoordinatorError {
                    throw ChatClientError(error)
                } catch let error as InferenceSessionsError {
                    throw ChatClientError(error, conversationID: responseEvent.conversation_id)
                }
            },
            cancelActive: { conversationID in
                await coordinator.cancel(conversationID: conversationID)
            },
            requiresConnection: { conversationID in
                await coordinator.requiresConnection(conversationID: conversationID)
            },
            reset: {
                await coordinator.reset()
            }
        )
    }
}

private actor ChatCoordinator {
    private struct ConversationContext: Sendable {
        var provider: ProviderSnapshot
        var session: SessionState?
    }

    private struct ActiveResponse: Sendable {
        var responseID: UUID
        var conversationID: UUID
        var provider: ProviderSnapshot
        var session: SessionState?
        var task: Task<LlmResponseResult, Error>?
        var isCancelling: Bool = false
    }

    fileprivate enum ChatCoordinatorError: Error, Equatable {
        case missingDescriptor(conversationID: UUID)
        case missingResponseEnvelope(conversationID: UUID)
        case missingCorrelation(messageID: UUID)
        case sessionUnavailable(conversationID: UUID)
        case providerMismatch(conversationID: UUID, expected: UUID, actual: UUID)
        case sessionNotConnected(conversationID: UUID)
    }

    private let logger = Logger(label: "ChatClientCoordinator")
    private let capabilitySessions: CapabilitySessionsClient
    private let inferenceSessions: InferenceSessionsClient

    private var contexts: [UUID: ConversationContext] = [:]
    private var activeResponses: [UUID: UUID] = [:]
    private var responses: [UUID: ActiveResponse] = [:]

    init(
        capabilitySessions: CapabilitySessionsClient,
        inferenceSessions: InferenceSessionsClient
    ) {
        self.capabilitySessions = capabilitySessions
        self.inferenceSessions = inferenceSessions
    }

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

private extension ChatCoordinator {
    private func composePrompt(from items: [ConversationItemsCreateEvent.Item]) -> String {
        items
            .map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.isEmpty == false }
            .joined(separator: "\n\n")
    }

    private func clear(conversationID: UUID, responseID: UUID) {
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

    private func activeResponse(for conversationID: UUID) -> ActiveResponse? {
        guard let responseID = activeResponses[conversationID] else { return nil }
        return responses[responseID]
    }

    private func cancel(response: ActiveResponse) async {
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

    private func resolveSessionState(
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

    private func resolveSessionState(for response: ActiveResponse) async throws -> SessionState {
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

    private func validate(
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

    private func storeActiveResponse(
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

    private func date() -> Date { Date() }
}

private enum ChatClientKey: DependencyKey {
    static let liveValue = ChatClient.unimplemented
    static let testValue = ChatClient.testValue
    static let previewValue = ChatClient.testValue
}

extension DependencyValues {
    var chat: ChatClient {
        get { self[ChatClientKey.self] }
        set { self[ChatClientKey.self] = newValue }
    }
}

private extension ChatClientError {
    init(_ error: ChatCoordinator.ChatCoordinatorError) {
        switch error {
        case let .missingDescriptor(conversationID):
            self = .missingContext(conversationID: conversationID)
        case let .missingResponseEnvelope(conversationID):
            self = .missingResponseEnvelope(conversationID: conversationID)
        case let .missingCorrelation(messageID):
            self = .missingCorrelation(messageID: messageID)
        case let .sessionUnavailable(conversationID):
            self = .sessionUnavailable(conversationID: conversationID)
        case let .providerMismatch(conversationID, expected, actual):
            self = .providerMismatch(
                conversationID: conversationID,
                expectedProvider: expected,
                actualProvider: actual
            )
        case let .sessionNotConnected(conversationID):
            self = .sessionNotConnected(conversationID: conversationID)
        }
    }

    init(_ error: InferenceSessionsError, conversationID: UUID) {
        switch error {
        case .sessionUnavailable:
            self = .sessionUnavailable(conversationID: conversationID)
        case .sessionNotConnected:
            self = .sessionNotConnected(conversationID: conversationID)
        case .providerUnavailable, .unsupportedCapability:
            self = .sessionUnavailable(conversationID: conversationID)
        }
    }
}
