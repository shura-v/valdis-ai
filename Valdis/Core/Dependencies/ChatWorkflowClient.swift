import ComposableArchitecture
import Dependencies
import Foundation
import Logging
import XCTestDynamicOverlay

struct ChatWorkflowClient: Sendable {
    var submit: @Sendable (
        _ event: ProviderResponseCreateEvent,
        _ descriptor: ProviderDescriptor
    ) async throws -> Void

    var cancelActive: @Sendable (
        _ conversationID: UUID,
        _ descriptor: ProviderDescriptor
    ) async -> Void

    var registerTerminalEvent: @Sendable (_ event: LlmSessionEvent) async -> Void

    var requiresConnection: @Sendable (_ descriptor: ProviderDescriptor) -> Bool

    var reset: @Sendable () async -> Void
}

extension ChatWorkflowClient {
    static let unimplemented = Self(
        submit: { _, _ in
            XCTFail("ChatWorkflowClient.submit is unimplemented")
        },
        cancelActive: { _, _ in
            XCTFail("ChatWorkflowClient.cancelActive is unimplemented")
        },
        registerTerminalEvent: { event in
            XCTFail("ChatWorkflowClient.registerTerminalEvent is unimplemented: \(event)")
        },
        requiresConnection: { _ in
            XCTFail("ChatWorkflowClient.requiresConnection is unimplemented")
            return true
        },
        reset: {
            XCTFail("ChatWorkflowClient.reset is unimplemented")
        }
    )
}

extension ChatWorkflowClient {
    static let testValue = Self(
        submit: { _, _ in },
        cancelActive: { _, _ in },
        registerTerminalEvent: { _ in },
        requiresConnection: { _ in false },
        reset: {}
    )
}

extension ChatWorkflowClient {
    static func live(
        registry: SessionRegistry,
        capabilityFactory: LlmCapabilityFactory,
        policy: SessionPolicy,
        uuid: IdGenerator
    ) -> Self {
        let coordinator = ChatWorkflowCoordinator(
            registry: registry,
            capabilityFactory: capabilityFactory,
            policy: policy,
            uuid: uuid
        )

        return Self(
            submit: { event, descriptor in
                try await coordinator.submit(event: event, descriptor: descriptor)
            },
            cancelActive: { conversationID, descriptor in
                await coordinator.cancel(conversationID: conversationID, descriptor: descriptor)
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

private actor ChatWorkflowCoordinator {
    private let registry: SessionRegistry
    private let capabilityFactory: LlmCapabilityFactory
    private let policy: SessionPolicy
    private let uuid: IdGenerator
    private let logger = Logger(label: "Core.ChatWorkflowCoordinator")

    private struct ActiveResponse: Sendable {
        var responseID: UUID
        var descriptor: ProviderDescriptor
        var sessionKey: SessionKey
    }

    private var activeResponses: [UUID: UUID] = [:]
    private var responses: [UUID: ActiveResponse] = [:]

    init(
        registry: SessionRegistry,
        capabilityFactory: LlmCapabilityFactory,
        policy: SessionPolicy,
        uuid: IdGenerator
    ) {
        self.registry = registry
        self.capabilityFactory = capabilityFactory
        self.policy = policy
        self.uuid = uuid
    }

    func submit(
        event: ProviderResponseCreateEvent,
        descriptor: ProviderDescriptor
    ) async throws {
        try Task.checkCancellation()

        var submitMetadata = metadata(
            conversationID: event.conversation_id,
            descriptor: descriptor
        )
        submitMetadata["messageCount"] = .stringConvertible(event.messages.count)
        logger.info("Submit invoked", metadata: submitMetadata)

        guard event.messages.isEmpty == false else {
            logger.debug(
                "Ignoring empty inference payload",
                metadata: submitMetadata
            )
            return
        }

        let prompt = composePrompt(from: event.messages)
        guard prompt.isEmpty == false else {
            logger.debug(
                "All messages resolved to empty prompt",
                metadata: submitMetadata
            )
            return
        }

        submitMetadata["promptLength"] = .stringConvertible(prompt.count)
        logger.debug("Prompt prepared", metadata: submitMetadata)

        let responseID = uuid.next()
        submitMetadata["responseId"] = .string(responseID.uuidString)
        logger.debug("Acquiring session", metadata: submitMetadata)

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
                    self.logger.debug(
                        "Creating new LLM session",
                        metadata: self.metadata(descriptor: descriptor)
                    )
                    let capability = try await capabilityFactory.make(descriptor)
                    return LlmSession(
                        descriptor: descriptor,
                        capability: capability,
                        policy: policy
                    )
                },
                onTeardown: { session in
                    self.logger.debug(
                        "Tearing down LLM session",
                        metadata: self.metadata(descriptor: descriptor)
                    )
                    await session.teardown()
                }
            )
        } catch {
            logger.error(
                "Failed to acquire session",
                metadata: metadata(
                    conversationID: event.conversation_id,
                    descriptor: descriptor,
                    extra: ["error": .string(String(describing: error))]
                )
            )
            throw error
        }

        let sessionMetadata = submitMetadata

        do {
            try await cancelIfNeeded(
                conversationID: event.conversation_id,
                descriptor: descriptor,
                session: session
            )

            let request = LlmInferenceRequest(
                conversationID: event.conversation_id,
                responseID: responseID,
                prompt: prompt,
                modelID: event.model,
                params: event.params
            )

            logger.info("Dispatching inference request", metadata: sessionMetadata)

            try await session.createResponse(request)
            logger.info("Inference accepted", metadata: sessionMetadata)

            storeActiveResponse(
                conversationID: event.conversation_id,
                responseID: responseID,
                descriptor: descriptor,
                sessionKey: key,
                metadata: submitMetadata
            )
        } catch {
            Task { await registry.release(key: key) }
            throw error
        }
    }

    func cancel(
        conversationID: UUID,
        descriptor: ProviderDescriptor
    ) async {
        await withSessionIfPossible(conversationID: conversationID, descriptor: descriptor) { session in
            await cancelIfNeeded(
                conversationID: conversationID,
                descriptor: descriptor,
                session: session
            )
        }
    }

    func register(event: LlmSessionEvent) {
        switch event {
        case let .responseCompleted(payload):
            let descriptor = responses[payload.responseID]?.descriptor
            logger.info(
                "Response completed",
                metadata: metadata(
                    conversationID: payload.conversationID,
                    descriptor: descriptor,
                    responseID: payload.responseID
                )
            )
            clear(conversationID: payload.conversationID, responseID: payload.responseID)
        case let .responseFailed(payload):
            let descriptor = responses[payload.responseID]?.descriptor
            logger.error(
                "Response failed",
                metadata: metadata(
                    conversationID: payload.conversationID,
                    descriptor: descriptor,
                    responseID: payload.responseID,
                    extra: ["error": .string(payload.error.message)]
                )
            )
            clear(conversationID: payload.conversationID, responseID: payload.responseID)
        case let .responseCancelled(payload):
            let descriptor = responses[payload.responseID]?.descriptor
            logger.info(
                "Response cancelled",
                metadata: metadata(
                    conversationID: payload.conversationID,
                    descriptor: descriptor,
                    responseID: payload.responseID
                )
            )
            clear(conversationID: payload.conversationID, responseID: payload.responseID)
        default:
            break
        }
    }

    nonisolated func requiresConnection(descriptor: ProviderDescriptor) -> Bool {
        descriptor.connectionType == .serverBacked
    }

    func reset() {
        let retained = responses.values
        activeResponses.removeAll()
        responses.removeAll()
        for response in retained {
            Task { await registry.release(key: response.sessionKey) }
        }
    }
}

private extension ChatWorkflowCoordinator {
    func composePrompt(from messages: [ProviderResponseCreateEvent.Message]) -> String {
        messages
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
        Task { await registry.release(key: response.sessionKey) }
    }

    func cancelIfNeeded(
        conversationID: UUID,
        descriptor: ProviderDescriptor,
        session: LlmSession
    ) async {
        guard let responseID = activeResponses[conversationID],
              let tracked = responses[responseID]
        else {
            logger.debug(
                "No active response to cancel",
                metadata: metadata(
                    conversationID: conversationID,
                    descriptor: descriptor
                )
            )
            return
        }

        logger.info(
            "Cancelling active inference",
            metadata: metadata(
                conversationID: conversationID,
                descriptor: tracked.descriptor,
                responseID: tracked.responseID
            )
        )

        let cancellation = LlmResponseCancellation(
            conversationID: conversationID,
            responseID: tracked.responseID
        )

        let events = await session.events()

        guard let preflight = activeResponses[conversationID],
              preflight == tracked.responseID
        else {
            return
        }

        do {
            try await session.cancelResponse(cancellation)
        } catch is CancellationError {
            return
        } catch {
            logger.error(
                "Failed to cancel inference",
                metadata: metadata(
                    conversationID: conversationID,
                    descriptor: tracked.descriptor,
                    responseID: tracked.responseID,
                    extra: ["error": .string(String(describing: error))]
                )
            )
            activeResponses.removeValue(forKey: conversationID)
            responses.removeValue(forKey: tracked.responseID)
            return
        }

        guard let pending = activeResponses[conversationID],
              pending == tracked.responseID
        else {
            return
        }

        await waitForTermination(
            conversationID: conversationID,
            responseID: tracked.responseID,
            events: events
        )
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

        let descriptor = responses[responseID]?.descriptor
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
                    responseID: responseID,
                    descriptor: descriptor
                )

            case .finished:
                logger.warning(
                    "Terminated without matching event",
                    metadata: metadata(
                        conversationID: conversationID,
                        descriptor: descriptor,
                        responseID: responseID
                    )
                )
                clear(conversationID: conversationID, responseID: responseID)

            case .timedOut:
                logger.warning(
                    "Cancellation timed out before terminal event",
                    metadata: metadata(
                        conversationID: conversationID,
                        descriptor: descriptor,
                        responseID: responseID
                    )
                )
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
        responseID: UUID,
        descriptor: ProviderDescriptor?
    ) {
        switch event {
        case .responseCancelled:
            logger.info(
                "Observed cancellation",
                metadata: metadata(
                    conversationID: conversationID,
                    descriptor: descriptor,
                    responseID: responseID
                )
            )
            clear(conversationID: conversationID, responseID: responseID)

        case .responseCompleted:
            logger.info(
                "Observed completion",
                metadata: metadata(
                    conversationID: conversationID,
                    descriptor: descriptor,
                    responseID: responseID
                )
            )
            clear(conversationID: conversationID, responseID: responseID)

        case let .responseFailed(payload):
            logger.error(
                "Observed failure",
                metadata: metadata(
                    conversationID: conversationID,
                    descriptor: descriptor,
                    responseID: responseID,
                    extra: ["error": .string(payload.error.message)]
                )
            )
            clear(conversationID: conversationID, responseID: responseID)

        case .error:
            logger.error(
                "Observed session error",
                metadata: metadata(
                    conversationID: conversationID,
                    descriptor: descriptor,
                    responseID: responseID
                )
            )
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
        descriptor: ProviderDescriptor,
        sessionKey: SessionKey,
        metadata: Logger.Metadata
    ) {
        responses[responseID] = ActiveResponse(
            responseID: responseID,
            descriptor: descriptor,
            sessionKey: sessionKey
        )
        activeResponses[conversationID] = responseID
        logger.debug("Tracking active response", metadata: metadata)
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

        logger.debug(
            "Requesting session from registry",
            metadata: metadata(descriptor: descriptor)
        )

        return try await registry.withSession(
            key: key,
            create: {
                self.logger.debug(
                    "Creating new LLM session",
                    metadata: self.metadata(descriptor: descriptor)
                )
                let capability = try await capabilityFactory.make(descriptor)
                return LlmSession(
                    descriptor: descriptor,
                    capability: capability,
                    policy: policy
                )
            },
            onTeardown: { session in
                self.logger.debug(
                    "Tearing down LLM session",
                    metadata: self.metadata(descriptor: descriptor)
                )
                await session.teardown()
            },
            body
        )
    }

    func withSessionIfPossible(
        conversationID: UUID,
        descriptor: ProviderDescriptor,
        _ body: @Sendable (LlmSession) async -> Void
    ) async {
        do {
            try await withSession(descriptor: descriptor) { session in
                await body(session)
                return ()
            }
        } catch {
            logger.error(
                "Failed to access session during cancellation",
                metadata: metadata(
                    conversationID: conversationID,
                    descriptor: descriptor,
                    extra: ["error": .string(String(describing: error))]
                )
            )
        }
    }
}

private extension ChatWorkflowCoordinator {
    nonisolated func metadata(
        conversationID: UUID? = nil,
        descriptor: ProviderDescriptor? = nil,
        responseID: UUID? = nil,
        extra: Logger.Metadata = [:]
    ) -> Logger.Metadata {
        var metadata = extra
        if let descriptor {
            metadata["providerId"] = .string(descriptor.id.uuidString)
            metadata["providerKind"] = .string(descriptor.kind.rawValue)
            metadata["connectionType"] = .string(descriptor.connectionType.rawValue)
            if descriptor.baseURL.isEmpty == false {
                metadata["baseURL"] = .string(descriptor.baseURL)
            }
        }
        if let conversationID {
            metadata["conversationId"] = .string(conversationID.uuidString)
        }
        if let responseID {
            metadata["responseId"] = .string(responseID.uuidString)
        }
        return metadata
    }
}

private enum ChatWorkflowClientKey: DependencyKey {
    static var liveValue: ChatWorkflowClient {
        let dependencies = LiveDependencies()
        return .live(
            registry: dependencies.sessionRegistry,
            capabilityFactory: dependencies.capabilityFactory,
            policy: dependencies.sessionPolicy,
            uuid: dependencies.uuid
        )
    }

    static var testValue: ChatWorkflowClient { .testValue }
}

private struct LiveDependencies {
    @Dependency(\.sessionRegistry) var sessionRegistry
    @Dependency(\.llmCapabilityFactory) var capabilityFactory
    @Dependency(\.sessionPolicy) var sessionPolicy
    @Dependency(\.uuid) var uuid
}

extension DependencyValues {
    var chatWorkflow: ChatWorkflowClient {
        get { self[ChatWorkflowClientKey.self] }
        set { self[ChatWorkflowClientKey.self] = newValue }
    }
}
