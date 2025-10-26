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
        uuid: UUIDGenerator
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
    private let uuid: UUIDGenerator
    private let logger = Logger(label: "Core.ChatWorkflowCoordinator")

    private struct ActiveResponse: Sendable {
        var responseID: UUID
    }

    private var activeResponses: [UUID: ActiveResponse] = [:]

    init(
        registry: SessionRegistry,
        capabilityFactory: LlmCapabilityFactory,
        policy: SessionPolicy,
        uuid: UUIDGenerator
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

        guard event.messages.isEmpty == false else {
            logger.debug(
                "Ignoring empty inference payload",
                metadata: ["conversationId": .string(event.conversation_id.uuidString)]
            )
            return
        }

        let prompt = composePrompt(from: event.messages)
        guard prompt.isEmpty == false else {
            logger.debug(
                "All messages resolved to empty prompt",
                metadata: ["conversationId": .string(event.conversation_id.uuidString)]
            )
            return
        }

        let responseID = uuid.next()
        let didCreateResponse = try await withSession(descriptor: descriptor) { session in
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

            logger.debug(
                "Starting inference",
                metadata: [
                    "conversationId": .string(event.conversation_id.uuidString),
                    "responseId": .string(responseID.uuidString)
                ]
            )

            try await session.createResponse(request)
            return true
        }

        if didCreateResponse {
            activeResponses[event.conversation_id] = ActiveResponse(responseID: responseID)
        }
    }

    func cancel(
        conversationID: UUID,
        descriptor: ProviderDescriptor
    ) async {
        await withSessionIfPossible(descriptor: descriptor) { session in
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
            clear(conversationID: payload.conversationID, responseID: payload.responseID)
        case let .responseFailed(payload):
            clear(conversationID: payload.conversationID, responseID: payload.responseID)
        case let .responseCancelled(payload):
            clear(conversationID: payload.conversationID, responseID: payload.responseID)
        default:
            break
        }
    }

    nonisolated func requiresConnection(descriptor: ProviderDescriptor) -> Bool {
        descriptor.connectionType == .serverBacked
    }

    func reset() {
        activeResponses.removeAll()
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
        guard let stored = activeResponses[conversationID], stored.responseID == responseID else {
            return
        }
        activeResponses.removeValue(forKey: conversationID)
    }

    func cancelIfNeeded(
        conversationID: UUID,
        descriptor: ProviderDescriptor,
        session: LlmSession
    ) async {
        guard let active = activeResponses[conversationID] else {
            return
        }

        logger.debug(
            "Cancelling active inference",
            metadata: [
                "conversationId": .string(conversationID.uuidString),
                "responseId": .string(active.responseID.uuidString)
            ]
        )

        let cancellation = LlmResponseCancellation(
            conversationID: conversationID,
            responseID: active.responseID
        )

        let events = await session.events()

        guard let preflight = activeResponses[conversationID],
              preflight.responseID == active.responseID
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
                metadata: [
                    "conversationId": .string(conversationID.uuidString),
                    "error": .string(String(describing: error))
                ]
            )
            activeResponses.removeValue(forKey: conversationID)
            return
        }

        guard let pending = activeResponses[conversationID],
              pending.responseID == active.responseID
        else {
            return
        }

        await waitForTermination(
            conversationID: conversationID,
            responseID: active.responseID,
            events: events
        )
    }

    func waitForTermination(
        conversationID: UUID,
        responseID: UUID,
        events: AsyncStream<LlmSessionEvent>
    ) async {
        var iterator = events.makeAsyncIterator()

        while let event = await iterator.next() {
            switch event {
            case let .responseCancelled(payload)
                where payload.conversationID == conversationID && payload.responseID == responseID:
                clear(conversationID: conversationID, responseID: responseID)
                return

            case let .responseCompleted(payload)
                where payload.conversationID == conversationID && payload.responseID == responseID:
                clear(conversationID: conversationID, responseID: responseID)
                return

            case let .responseFailed(payload)
                where payload.conversationID == conversationID && payload.responseID == responseID:
                clear(conversationID: conversationID, responseID: responseID)
                return

            case .error:
                activeResponses.removeValue(forKey: conversationID)
                return

            default:
                continue
            }
        }

        activeResponses.removeValue(forKey: conversationID)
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

    func withSessionIfPossible(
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
                metadata: [
                    "error": .string(String(describing: error)),
                    "baseURL": .string(descriptor.baseURL)
                ]
            )
        }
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
