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
        _ itemsEvent: ConversationItemsCreateEvent,
        _ responseEvent: ConversationResponseCreateEvent,
        _ currentConnectionId: UUID?
    ) async throws -> Task<LlmResponseResult, Error>

    var cancelActive: @Sendable (
        _ conversationID: UUID?,
        _ currentConnectionId: UUID?
    ) async -> Void

    var cancelAllForConnection: @Sendable (_ currentConnectionId: UUID) async -> Void

    var requiresConnection: @Sendable (_ conversationID: UUID) async -> Bool

    var reset: @Sendable () async -> Void
}

enum ChatClientError: Error, Equatable {
    case sessionUnavailable(conversationID: UUID)
    case missingContext(conversationID: UUID)
    case mismatchedEnvelope
    case missingCorrelation(messageID: UUID)
    case providerMismatch(conversationID: UUID, expectedProvider: UUID, actualProvider: UUID)
    case sessionNotConnected(conversationID: UUID)
}

extension ChatClient {
    static let unimplemented = Self(
        setConversationContext: { _, _, _ in
            XCTFail("ChatClient.setConversationContext is unimplemented")
        },
        submit: { _, _, _ in
            XCTFail("ChatClient.submit is unimplemented")
            return Task<LlmResponseResult, Error> {
                throw CancellationError()
            }
        },
        cancelActive: { _, _ in
            XCTFail("ChatClient.cancelActive is unimplemented")
        },
        cancelAllForConnection: { _ in
            XCTFail("ChatClient.cancelAllForConnection is unimplemented")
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
        submit: { _, _, _ in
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
        cancelActive: { _, _ in },
        cancelAllForConnection: { _ in },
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
            submit: { itemsEvent, responseEvent, currentConnectionId in
                do {
                    return try await coordinator.submit(
                        itemsEvent: itemsEvent,
                        responseEvent: responseEvent,
                        currentConnectionId: currentConnectionId
                    )
                } catch let error as ChatCoordinator.ChatCoordinatorError {
                    throw ChatClientError(error)
                } catch let error as InferenceSessionsError {
                    throw ChatClientError(error, conversationID: itemsEvent.conversation_id)
                }
            },
            cancelActive: { conversationID, currentConnectionId in
                await coordinator.cancel(
                    conversationID: conversationID,
                    currentConnectionId: currentConnectionId
                )
            },
            cancelAllForConnection: { currentConnectionId in
                await coordinator.cancelAll(currentConnectionId: currentConnectionId)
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
        var connectionID: UUID?
        var task: Task<LlmResponseResult, Error>?
        var isCancelling: Bool = false
    }

    fileprivate enum ChatCoordinatorError: Error, Equatable {
        case missingDescriptor(conversationID: UUID)
        case mismatchedEnvelope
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
    private var responsesByConnection: [UUID: Set<UUID>] = [:]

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
        itemsEvent: ConversationItemsCreateEvent,
        responseEvent: ConversationResponseCreateEvent,
        currentConnectionId: UUID?
    ) async throws -> Task<LlmResponseResult, Error> {
        try Task.checkCancellation()

        guard itemsEvent.items.isEmpty == false else {
            return Task {
                .cancelled(
                    ConversationResponseCancelledEvent(
                        conversationID: itemsEvent.conversation_id,
                        responseID: responseEvent.response_id,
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
                        responseID: responseEvent.response_id,
                        updatedAt: date()
                    )
                )
            }
        }

        guard let context = contexts[itemsEvent.conversation_id] else {
            throw ChatCoordinatorError.missingDescriptor(conversationID: itemsEvent.conversation_id)
        }

        guard responseEvent.conversation_id == itemsEvent.conversation_id,
              responseEvent.request_id == itemsEvent.request_id else {
            throw ChatCoordinatorError.mismatchedEnvelope
        }

        guard itemsEvent.items.contains(where: { $0.id == responseEvent.reply_to }) else {
            throw ChatCoordinatorError.missingCorrelation(messageID: responseEvent.reply_to)
        }

        let sessionState = try await resolveSessionState(
            conversationID: itemsEvent.conversation_id,
            context: context
        )

        let request = LlmInferenceRequest(
            conversationID: itemsEvent.conversation_id,
            responseID: responseEvent.response_id,
            requestID: itemsEvent.request_id,
            replyToMessageID: responseEvent.reply_to,
            items: itemsEvent.items,
            prompt: prompt,
            modelID: responseEvent.model,
            params: responseEvent.params
        )

        let active = storeActiveResponse(
            conversationID: itemsEvent.conversation_id,
            responseID: responseEvent.response_id,
            provider: context.provider,
            session: sessionState,
            connectionID: currentConnectionId
        )

        let inferenceSessions = self.inferenceSessions
        let conversationID = itemsEvent.conversation_id
        let responseID = responseEvent.response_id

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

        if var stored = responses[responseEvent.response_id] {
            stored.task = task
            responses[responseEvent.response_id] = stored
        } else {
            var updated = active
            updated.task = task
            responses[responseEvent.response_id] = updated
        }

        return task
    }

    func cancel(
        conversationID: UUID?,
        currentConnectionId: UUID?
    ) async {
        var responseIDs: Set<UUID> = []

        if let conversationID,
           let responseID = activeResponses[conversationID] {
            responseIDs.insert(responseID)
        }

        if let currentConnectionId,
           let associated = responsesByConnection[currentConnectionId] {
            responseIDs.formUnion(associated)
        }

        guard responseIDs.isEmpty == false else { return }

        for responseID in responseIDs {
            guard let response = responses[responseID] else { continue }
            await cancel(response: response)
        }
    }

    func cancelAll(currentConnectionId: UUID) async {
        await cancel(conversationID: nil, currentConnectionId: currentConnectionId)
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
        responsesByConnection.removeAll()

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
        guard let response = responses.removeValue(forKey: responseID) else {
            if let stored = activeResponses[conversationID], stored == responseID {
                activeResponses.removeValue(forKey: conversationID)
            }
            return
        }

        if let stored = activeResponses[conversationID], stored == responseID {
            activeResponses.removeValue(forKey: conversationID)
        }

        removeConnectionMapping(for: response)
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
        session: SessionState?,
        connectionID: UUID?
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
            connectionID: connectionID,
            task: nil
        )

        activeResponses[conversationID] = responseID
        responses[responseID] = response
        addConnectionMapping(for: response)
        return response
    }

    private func addConnectionMapping(for response: ActiveResponse) {
        guard let connectionID = response.connectionID else { return }
        var set = responsesByConnection[connectionID] ?? Set()
        set.insert(response.responseID)
        responsesByConnection[connectionID] = set
    }

    private func removeConnectionMapping(for response: ActiveResponse) {
        guard let connectionID = response.connectionID else { return }
        var set = responsesByConnection[connectionID] ?? Set()
        set.remove(response.responseID)
        if set.isEmpty {
            responsesByConnection.removeValue(forKey: connectionID)
        } else {
            responsesByConnection[connectionID] = set
        }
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
        case .mismatchedEnvelope:
            self = .mismatchedEnvelope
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
