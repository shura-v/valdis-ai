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
    ) async throws -> Void

    var cancelActive: @Sendable (
        _ conversationID: UUID?,
        _ currentConnectionId: UUID?
    ) async -> Void

    var cancelAllForConnection: @Sendable (_ currentConnectionId: UUID) async -> Void

    var registerTerminalEvent: @Sendable (_ event: LlmSessionEvent) async -> Void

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
        },
        cancelActive: { _, _ in
            XCTFail("ChatClient.cancelActive is unimplemented")
        },
        cancelAllForConnection: { _ in
            XCTFail("ChatClient.cancelAllForConnection is unimplemented")
        },
        registerTerminalEvent: { event in
            XCTFail("ChatClient.registerTerminalEvent is unimplemented: \(event)")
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
        submit: { _, _, _ in },
        cancelActive: { _, _ in },
        cancelAllForConnection: { _ in },
        registerTerminalEvent: { _ in },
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
                    try await coordinator.submit(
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
            registerTerminalEvent: { event in
                await coordinator.register(event: event)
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
    ) async throws {
        try Task.checkCancellation()

        guard itemsEvent.items.isEmpty == false else { return }

        let prompt = composePrompt(from: itemsEvent.items)
        guard prompt.isEmpty == false else { return }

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

        if let existing = activeResponse(for: itemsEvent.conversation_id) {
            await cancel(response: existing)
        }

        logger.debug(
            "response.create.dispatch",
            metadata: [
                "conversationId": .string(itemsEvent.conversation_id.uuidString),
                "responseId": .string(responseEvent.response_id.uuidString),
                "requestId": .string(itemsEvent.request_id.uuidString)
            ]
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

        try await withSession(state: sessionState) { session in
            try await session.createResponse(request)
        }

        storeActiveResponse(
            conversationID: itemsEvent.conversation_id,
            responseID: responseEvent.response_id,
            provider: context.provider,
            session: sessionState,
            connectionID: currentConnectionId
        )

        logger.debug(
            "response.create.dispatched",
            metadata: [
                "conversationId": .string(itemsEvent.conversation_id.uuidString),
                "responseId": .string(responseEvent.response_id.uuidString)
            ]
        )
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

    func register(event: LlmSessionEvent) {
        switch event {
        case let .responseCompleted(payload):
            logger.debug(
                "response.completed",
                metadata: [
                    "conversationId": .string(payload.conversationID.uuidString),
                    "responseId": .string(payload.responseID.uuidString)
                ]
            )
            clear(conversationID: payload.conversationID, responseID: payload.responseID)
        case let .responseFailed(payload):
            logger.debug(
                "response.failed",
                metadata: [
                    "conversationId": .string(payload.conversationID.uuidString),
                    "responseId": .string(payload.responseID.uuidString)
                ]
            )
            clear(conversationID: payload.conversationID, responseID: payload.responseID)
        case let .responseCancelled(payload):
            logger.debug(
                "response.cancelled",
                metadata: [
                    "conversationId": .string(payload.conversationID.uuidString),
                    "responseId": .string(payload.responseID.uuidString)
                ]
            )
            clear(conversationID: payload.conversationID, responseID: payload.responseID)
        case let .responseCreated(payload):
            logger.debug(
                "response.created",
                metadata: [
                    "conversationId": .string(payload.conversationID.uuidString),
                    "responseId": .string(payload.responseID.uuidString)
                ]
            )
        default:
            break
        }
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
        activeResponses.removeAll()
        responses.removeAll()
        responsesByConnection.removeAll()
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
        responses[response.responseID] = stored

        do {
            let sessionState = try await resolveSessionState(for: response)
            try await withSession(state: sessionState) { session in
                let cancellation = LlmResponseCancellation(
                    conversationID: conversationID,
                    responseID: response.responseID
                )

                do {
                    try await session.cancelResponse(cancellation)
                } catch is CancellationError {
                    return
                }

                Task { [conversationID, responseID = response.responseID, session] in
                    let events = await session.events()
                    await self.waitForTermination(
                        conversationID: conversationID,
                        responseID: responseID,
                        events: events
                    )
                }
            }
        } catch {
            logger.warning(
                "response.cancel.failed",
                metadata: [
                    "conversationId": .string(conversationID.uuidString),
                    "responseId": .string(response.responseID.uuidString),
                    "error": .string(String(describing: error))
                ]
            )
            clear(conversationID: conversationID, responseID: response.responseID)
        }
    }

    private func removeConnectionMapping(for response: ActiveResponse) {
        guard let connectionID = response.connectionID else { return }
        guard var set = responsesByConnection[connectionID] else { return }
        set.remove(response.responseID)
        if set.isEmpty {
            responsesByConnection.removeValue(forKey: connectionID)
        } else {
            responsesByConnection[connectionID] = set
        }
    }

    private func waitForTermination(
        conversationID: UUID,
        responseID: UUID,
        events: AsyncStream<LlmSessionEvent>
    ) async {
        var iterator = events.makeAsyncIterator()
        var handled = false
        while Task.isCancelled == false,
              let event = await iterator.next() {
            if let terminal = handleIfTerminal(
                event,
                conversationID: conversationID,
                responseID: responseID
            ) {
                handled = true
                handleTerminationEvent(
                    terminal,
                    conversationID: conversationID,
                    responseID: responseID
                )
                break
            }
        }

        if handled == false {
            clear(conversationID: conversationID, responseID: responseID)
        }
    }

    private func handleIfTerminal(
        _ event: LlmSessionEvent,
        conversationID: UUID,
        responseID: UUID
    ) -> LlmSessionEvent? {
        switch event {
        case .responseCancelled,
             .responseCompleted,
             .responseFailed:
            return event

        case let .responseCreated(payload)
            where payload.conversationID == conversationID && payload.responseID == responseID:
            return event

        case .error:
            return event

        default:
            return nil
        }
    }

    private func handleTerminationEvent(
        _ event: LlmSessionEvent,
        conversationID: UUID,
        responseID: UUID
    ) {
        switch event {
        case .responseCancelled,
             .responseCompleted,
             .responseFailed,
             .error:
            clear(conversationID: conversationID, responseID: responseID)
        default:
            break
        }
    }

    private func storeActiveResponse(
        conversationID: UUID,
        responseID: UUID,
        provider: ProviderSnapshot,
        session: SessionState,
        connectionID: UUID?
    ) {
        contexts[conversationID]?.session = session

        let response = ActiveResponse(
            responseID: responseID,
            conversationID: conversationID,
            provider: provider,
            session: session,
            connectionID: connectionID,
            isCancelling: false
        )

        responses[responseID] = response
        activeResponses[conversationID] = responseID
        if let connectionID {
            var set = responsesByConnection[connectionID] ?? []
            set.insert(responseID)
            responsesByConnection[connectionID] = set
        }
    }

    private func resolveSessionState(
        conversationID: UUID,
        context: ConversationContext
    ) async throws -> SessionState {
        if let session = context.session {
            try validate(
                session: session,
                provider: context.provider,
                conversationID: conversationID
            )
            return session
        }

        if let current = await capabilitySessions.current(.llm) {
            try validate(
                session: current,
                provider: context.provider,
                conversationID: conversationID
            )
            contexts[conversationID]?.session = current
            return current
        }

        throw ChatCoordinatorError.sessionUnavailable(conversationID: conversationID)
    }

    private func resolveSessionState(for response: ActiveResponse) async throws -> SessionState {
        if let session = response.session {
            try validate(
                session: session,
                provider: response.provider,
                conversationID: response.conversationID
            )
            return session
        }

        if let context = contexts[response.conversationID] {
            let state = try await resolveSessionState(
                conversationID: response.conversationID,
                context: context
            )
            responses[response.responseID]?.session = state
            return state
        }

        if let current = await capabilitySessions.current(.llm) {
            try validate(
                session: current,
                provider: response.provider,
                conversationID: response.conversationID
            )
            contexts[response.conversationID]?.session = current
            responses[response.responseID]?.session = current
            return current
        }

        throw ChatCoordinatorError.sessionUnavailable(conversationID: response.conversationID)
    }

    private func validate(
        session: SessionState,
        provider: ProviderSnapshot,
        conversationID: UUID
    ) throws {
        guard let linked = session.provider else {
            throw ChatCoordinatorError.sessionUnavailable(conversationID: conversationID)
        }

        guard linked.id == provider.id else {
            throw ChatCoordinatorError.providerMismatch(
                conversationID: conversationID,
                expected: provider.id,
                actual: linked.id
            )
        }

        guard session.phase == .connected else {
            throw ChatCoordinatorError.sessionNotConnected(conversationID: conversationID)
        }

        if session.requiresConnection && session.connectionId == nil {
            throw ChatCoordinatorError.sessionUnavailable(conversationID: conversationID)
        }
    }

    private func withSession<R: Sendable>(
        state: SessionState,
        _ operation: @Sendable @escaping (LlmSession) async throws -> R
    ) async throws -> R {
        let box = InferenceSessionResultBox<R>()
        await capabilitySessions.withLlmSession(state.connectionId) { session in
            await box.run {
                try await operation(session)
            }
        }
        return try await box.resolve(capability: state.capability)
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
        case let .sessionUnavailable(conversationID: conversationID):
            self = .sessionUnavailable(conversationID: conversationID)
        case let .providerMismatch(conversationID: conversationID, expected: expected, actual: actual):
            self = .providerMismatch(
                conversationID: conversationID,
                expectedProvider: expected,
                actualProvider: actual
            )
        case let .sessionNotConnected(conversationID: conversationID):
            self = .sessionNotConnected(conversationID: conversationID)
        }
    }

    init(_ error: InferenceSessionsError, conversationID: UUID) {
        switch error {
        case .unsupportedCapability,
             .providerUnavailable,
             .sessionUnavailable:
            self = .sessionUnavailable(conversationID: conversationID)
        case .sessionNotConnected:
            self = .sessionNotConnected(conversationID: conversationID)
        }
    }
}

private enum ChatClientKey: DependencyKey {
    static var liveValue: ChatClient {
        let dependencies = LiveDependencies()
        return .live(
            capabilitySessions: dependencies.capabilitySessions,
            inferenceSessions: dependencies.inferenceSessions
        )
    }

    static var testValue: ChatClient { .testValue }
}

private struct LiveDependencies {
    @Dependency(\.capabilitySessions) var capabilitySessions
    @Dependency(\.inferenceSessions) var inferenceSessions
}

extension DependencyValues {
    var chat: ChatClient {
        get { self[ChatClientKey.self] }
        set { self[ChatClientKey.self] = newValue }
    }
}
