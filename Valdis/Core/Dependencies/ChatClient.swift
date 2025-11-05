import ComposableArchitecture
import Dependencies
import Foundation
import Logging
import XCTestDynamicOverlay

struct ChatClient: Sendable {
    var setConversationDescriptor: @Sendable (
        _ descriptor: ProviderDescriptor,
        _ conversationID: UUID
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

    var requiresConnection: @Sendable (_ descriptor: ProviderDescriptor) -> Bool

    var reset: @Sendable () async -> Void
}

extension ChatClient {
    static let unimplemented = Self(
        setConversationDescriptor: { _, _ in
            XCTFail("ChatClient.setConversationDescriptor is unimplemented")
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
        setConversationDescriptor: { _, _ in },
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
        registry: LegacySessionRegistry,
        capabilityFactory: LlmCapabilityFactory,
        policy: SessionPolicy,
        uuid: IdGenerator,
        sessionEvents: (@Sendable () async -> AsyncStream<CapabilitySessionRegistryEvent>)? = nil,
        capabilitySessions: CapabilitySessionsClient = .noop,
        inferenceSessions: InferenceSessionsClient = .noop
    ) -> Self {
        let coordinator = ChatCoordinator(
            registry: registry,
            capabilityFactory: capabilityFactory,
            policy: policy,
            uuid: uuid,
            sessionEvents: sessionEvents,
            capabilitySessions: capabilitySessions,
            inferenceSessions: inferenceSessions
        )

        return Self(
            setConversationDescriptor: { descriptor, conversationID in
                await coordinator.setDescriptor(descriptor, for: conversationID)
            },
            submit: { itemsEvent, responseEvent, currentConnectionId in
                try await coordinator.submit(
                    itemsEvent: itemsEvent,
                    responseEvent: responseEvent,
                    currentConnectionId: currentConnectionId
                )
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
            requiresConnection: { descriptor in
                coordinator.requiresConnection(descriptor: descriptor)
            },
            reset: {
                await coordinator.reset()
            }
        )
    }
}

private actor ChatCoordinator {
    private let logger = Logger(label: "ChatClientCoordinator")
    private let registry: LegacySessionRegistry
    private let capabilityFactory: LlmCapabilityFactory
    private let policy: SessionPolicy
    private let uuid: IdGenerator
    private let sessionEventsProvider: (@Sendable () async -> AsyncStream<CapabilitySessionRegistryEvent>)?
    private var capabilityEventsTask: Task<Void, Never>?
    private let capabilitySessions: CapabilitySessionsClient
    private let inferenceSessions: InferenceSessionsClient

    private struct ActiveResponse: Sendable {
        var responseID: UUID
        var sessionKey: SessionKey
        var descriptor: ProviderDescriptor
        var conversationID: UUID
        var connectionID: UUID?
    }

    private enum ChatCoordinatorError: Error, Equatable {
        case missingDescriptor(conversationID: UUID)
        case mismatchedEnvelope
        case missingCorrelation(messageID: UUID)
    }

    private var activeResponses: [UUID: UUID] = [:]
    private var responses: [UUID: ActiveResponse] = [:]
    private var responsesByConnection: [UUID: Set<UUID>] = [:]
    private var conversationDescriptors: [UUID: ProviderDescriptor] = [:]

    init(
        registry: LegacySessionRegistry,
        capabilityFactory: LlmCapabilityFactory,
        policy: SessionPolicy,
        uuid: IdGenerator,
        sessionEvents: (@Sendable () async -> AsyncStream<CapabilitySessionRegistryEvent>)?,
        capabilitySessions: CapabilitySessionsClient,
        inferenceSessions: InferenceSessionsClient
    ) {
        self.registry = registry
        self.capabilityFactory = capabilityFactory
        self.policy = policy
        self.uuid = uuid
        self.sessionEventsProvider = sessionEvents
        self.capabilityEventsTask = nil
        self.capabilitySessions = capabilitySessions
        self.inferenceSessions = inferenceSessions
        Task { [weak self] in
            await self?.startCapabilityEventsListenerIfNeeded()
        }
    }

    deinit {
        capabilityEventsTask?.cancel()
    }

    func setDescriptor(_ descriptor: ProviderDescriptor, for conversationID: UUID) {
        conversationDescriptors[conversationID] = descriptor
    }

    func submit(
        itemsEvent: ConversationItemsCreateEvent,
        responseEvent: ConversationResponseCreateEvent,
        currentConnectionId: UUID?
    ) async throws {
        try Task.checkCancellation()

        guard itemsEvent.items.isEmpty == false else {
            return
        }

        let prompt = composePrompt(from: itemsEvent.items)
        guard prompt.isEmpty == false else {
            return
        }

        guard let descriptor = conversationDescriptors[itemsEvent.conversation_id] else {
            throw ChatCoordinatorError.missingDescriptor(conversationID: itemsEvent.conversation_id)
        }

        guard responseEvent.conversation_id == itemsEvent.conversation_id,
              responseEvent.request_id == itemsEvent.request_id else {
            throw ChatCoordinatorError.mismatchedEnvelope
        }

        guard itemsEvent.items.contains(where: { $0.id == responseEvent.reply_to }) else {
            throw ChatCoordinatorError.missingCorrelation(messageID: responseEvent.reply_to)
        }

        let key = SessionKey(
            capability: .llm,
            providerID: descriptor.id,
            descriptor: descriptor
        )

        let capabilityFactory = self.capabilityFactory
        let policy = self.policy

        let session: LlmSession
        do {
            session = try await registry.acquire(
                key: key,
                create: {
                    let capability = try await capabilityFactory.make(descriptor)
                    return LlmSession(
                        descriptor: descriptor,
                        capability: capability,
                        policy: policy
                    )
                },
                onTeardown: { session in
                    await session.teardown()
                }
            )
        } catch {
            throw error
        }

        do {
            if let existing = activeResponse(for: itemsEvent.conversation_id) {
                await cancel(response: existing, using: session)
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

            try await session.createResponse(request)

            storeActiveResponse(
                conversationID: itemsEvent.conversation_id,
                responseID: responseEvent.response_id,
                sessionKey: key,
                descriptor: descriptor,
                connectionID: currentConnectionId
            )

            logger.debug(
                "response.create.dispatched",
                metadata: [
                    "conversationId": .string(itemsEvent.conversation_id.uuidString),
                    "responseId": .string(responseEvent.response_id.uuidString)
                ]
            )
        } catch {
            Task { await registry.release(key: key) }
            throw error
        }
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

    nonisolated func requiresConnection(descriptor: ProviderDescriptor) -> Bool {
        descriptor.connectionType == .serverBacked
    }

    func reset() async {
        await registry.reset(capability: .llm)
        activeResponses.removeAll()
        responses.removeAll()
        responsesByConnection.removeAll()
        conversationDescriptors.removeAll()
    }
}

private extension ChatCoordinator {
    func startCapabilityEventsListenerIfNeeded() async {
        guard capabilityEventsTask == nil, let sessionEventsProvider else { return }
        capabilityEventsTask = Task { [weak self] in
            let stream = await sessionEventsProvider()
            var iterator = stream.makeAsyncIterator()
            while Task.isCancelled == false, let event = await iterator.next() {
                guard let self else { break }
                await self.handleCapabilityEvent(event)
            }
        }
    }

    func handleCapabilityEvent(_ event: CapabilitySessionRegistryEvent) async {
        switch event {
        case let .willDisconnect(capability, _, reason):
            guard capability == .llm else { return }
            switch reason {
            case .selectionChanged, .explicitReset:
                await reset()
            case .idleEviction, .networkLost:
                break
            }
        case .activeProviderChanged:
            break
        }
    }

    func composePrompt(from items: [ConversationItemsCreateEvent.Item]) -> String {
        items
            .map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.isEmpty == false }
            .joined(separator: "\n\n")
    }

    func clear(conversationID: UUID, responseID: UUID) {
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
        Task { await registry.release(key: response.sessionKey) }
    }

    private func activeResponse(for conversationID: UUID) -> ActiveResponse? {
        guard let responseID = activeResponses[conversationID] else { return nil }
        return responses[responseID]
    }

    private func cancel(response: ActiveResponse) async {
        do {
            try await withSession(descriptor: response.descriptor) { session in
                await cancel(response: response, using: session)
                return ()
            }
        } catch {
            return
        }
    }

    private func cancel(
        response: ActiveResponse,
        using session: LlmSession
    ) async {
        let conversationID = response.conversationID
        guard let trackedResponseID = activeResponses[conversationID], trackedResponseID == response.responseID else {
            return
        }

        let cancellation = LlmResponseCancellation(
            conversationID: conversationID,
            responseID: response.responseID
        )

        do {
            try await session.cancelResponse(cancellation)
        } catch is CancellationError {
            return
        } catch {
            activeResponses.removeValue(forKey: conversationID)
            if let removed = responses.removeValue(forKey: response.responseID) {
                removeConnectionMapping(for: removed)
                Task { await registry.release(key: removed.sessionKey) }
            }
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

    func waitForTermination(
        conversationID: UUID,
        responseID: UUID,
        events: AsyncStream<LlmSessionEvent>
    ) async {
        enum WaitOutcome: Sendable {
            case event(LlmSessionEvent)
            case finished
            case timedOut
        }

        let timeout = policy.requestTimeout

        await withTaskGroup(of: WaitOutcome.self) { group in
            group.addTask { [conversationID, responseID, events] in
                if let event = await self.nextTerminationEvent(
                    conversationID: conversationID,
                    responseID: responseID,
                    events: events
                ) {
                    return .event(event)
                }
                return .finished
            }

            group.addTask { [timeout] in
                guard timeout > .zero else { return .timedOut }
                do {
                    try await Task.sleep(for: timeout)
                } catch {
                    return .timedOut
                }
                return .timedOut
            }

            guard let outcome = await group.next() else { return }
            group.cancelAll()

            switch outcome {
            case let .event(event):
                handleTerminationEvent(
                    event,
                    conversationID: conversationID,
                    responseID: responseID
                )

            case .finished:
                clear(conversationID: conversationID, responseID: responseID)

            case .timedOut:
                clear(conversationID: conversationID, responseID: responseID)
            }
        }
    }

    func nextTerminationEvent(
        conversationID: UUID,
        responseID: UUID,
        events: AsyncStream<LlmSessionEvent>
    ) async -> LlmSessionEvent? {
        var iterator = events.makeAsyncIterator()

        while Task.isCancelled == false, let event = await iterator.next() {
            switch event {
            case let .responseCancelled(payload)
                where payload.conversationID == conversationID && payload.responseID == responseID:
                return event

            case let .responseCompleted(payload)
                where payload.conversationID == conversationID && payload.responseID == responseID:
                return event

            case let .responseFailed(payload)
                where payload.conversationID == conversationID && payload.responseID == responseID:
                return event

            case .error:
                return event

            default:
                continue
            }
        }

        return nil
    }

    func handleTerminationEvent(
        _ event: LlmSessionEvent,
        conversationID: UUID,
        responseID: UUID
    ) {
        switch event {
        case .responseCancelled:
            clear(conversationID: conversationID, responseID: responseID)

        case .responseCompleted:
            clear(conversationID: conversationID, responseID: responseID)

        case .responseFailed:
            clear(conversationID: conversationID, responseID: responseID)

        case .error:
            activeResponses.removeValue(forKey: conversationID)
            if let tracked = responses.removeValue(forKey: responseID) {
                Task { await registry.release(key: tracked.sessionKey) }
            }

        default:
            break
        }
    }

    func storeActiveResponse(
        conversationID: UUID,
        responseID: UUID,
        sessionKey: SessionKey,
        descriptor: ProviderDescriptor,
        connectionID: UUID?
    ) {
        let response = ActiveResponse(
            responseID: responseID,
            sessionKey: sessionKey,
            descriptor: descriptor,
            conversationID: conversationID,
            connectionID: connectionID
        )
        responses[responseID] = response
        activeResponses[conversationID] = responseID
        if let connectionID {
            var set = responsesByConnection[connectionID] ?? []
            set.insert(responseID)
            responsesByConnection[connectionID] = set
        }
    }

    func withSession<R: Sendable>(
        descriptor: ProviderDescriptor,
        _ body: @Sendable (LlmSession) async throws -> R
    ) async throws -> R {
        let key = SessionKey(
            capability: .llm,
            providerID: descriptor.id,
            descriptor: descriptor
        )

        let capabilityFactory = self.capabilityFactory
        let policy = self.policy

        return try await registry.withSession(
            key: key,
            create: {
                let capability = try await capabilityFactory.make(descriptor)
                return LlmSession(
                    descriptor: descriptor,
                    capability: capability,
                    policy: policy
                )
            },
            onTeardown: { session in
                await session.teardown()
            },
            body
        )
    }

}

private enum ChatClientKey: DependencyKey {
    static var liveValue: ChatClient {
        let dependencies = LiveDependencies()
        return .live(
            registry: dependencies.sessionRegistry,
            capabilityFactory: dependencies.capabilityFactory,
            policy: dependencies.sessionPolicy,
            uuid: dependencies.uuid
        )
    }

    static var testValue: ChatClient { .testValue }
}

private struct LiveDependencies {
    @Dependency(\.sessionRegistry) var sessionRegistry
    @Dependency(\.llmCapabilityFactory) var capabilityFactory
    @Dependency(\.sessionPolicy) var sessionPolicy
    @Dependency(\.uuid) var uuid
}

extension DependencyValues {
    var chat: ChatClient {
        get { self[ChatClientKey.self] }
        set { self[ChatClientKey.self] = newValue }
    }
}
