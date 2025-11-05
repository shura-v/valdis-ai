import Foundation
import Logging

protocol InferenceRunning: Sendable {
    func run(_ request: InferenceRequest) async throws
}

struct InferenceRequest: Equatable, Sendable {
    var provider: ProviderSnapshot
    var session: SessionState?
    var conversationId: UUID
    var prompt: String
    var model: String
    var params: LLMParams?
    var initiatingConnectionId: UUID?
    var requestID: UUID?
    var responseID: UUID?
    var replyToMessageID: UUID?

    init(
        provider: ProviderSnapshot,
        session: SessionState? = nil,
        conversationId: UUID,
        prompt: String,
        model: String,
        params: LLMParams?,
        initiatingConnectionId: UUID?,
        requestID: UUID? = nil,
        responseID: UUID? = nil,
        replyToMessageID: UUID? = nil
    ) {
        self.provider = provider
        self.session = session
        self.conversationId = conversationId
        self.prompt = prompt
        self.model = model
        self.params = params
        self.initiatingConnectionId = initiatingConnectionId
        self.requestID = requestID
        self.responseID = responseID
        self.replyToMessageID = replyToMessageID
    }
}

actor InferenceRunner: InferenceRunning {
    private let sessionRegistry: LegacySessionRegistry
    private let capabilityFactory: LlmCapabilityFactory
    private let sessionPolicy: SessionPolicy
    private let conversationRepo: ConversationRepo
    private let messageRepo: MessageRepo
    private let inferenceStore: InferenceContextStore
    private let eventEmitter: any RealtimeEventEmitting
    private let dateProvider: DateProvider
    private let idGenerator: IdGenerator
    private let logger: Logger
    private let capabilitySessions: CapabilitySessionsClient
    private let inferenceSessions: InferenceSessionsClient

    init(
        sessionRegistry: LegacySessionRegistry,
        capabilityFactory: LlmCapabilityFactory,
        sessionPolicy: SessionPolicy,
        conversationRepo: ConversationRepo,
        messageRepo: MessageRepo,
        inferenceStore: InferenceContextStore,
        eventEmitter: any RealtimeEventEmitting,
        dateProvider: DateProvider,
        idGenerator: IdGenerator,
        logger: Logger = Logger(label: "Inference.Runner"),
        capabilitySessions: CapabilitySessionsClient = .noop,
        inferenceSessions: InferenceSessionsClient = .noop
    ) {
        self.sessionRegistry = sessionRegistry
        self.capabilityFactory = capabilityFactory
        self.sessionPolicy = sessionPolicy
        self.conversationRepo = conversationRepo
        self.messageRepo = messageRepo
        self.inferenceStore = inferenceStore
        self.eventEmitter = eventEmitter
        self.dateProvider = dateProvider
        self.idGenerator = idGenerator
        self.logger = logger
        self.capabilitySessions = capabilitySessions
        self.inferenceSessions = inferenceSessions
    }

    func run(_ request: InferenceRequest) async throws {
        let trimmedPrompt = request.prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmedPrompt.isEmpty == false else {
            logger.debug(
                "Skipping inference: prompt is empty",
                metadata: ["conversationId": .string(request.conversationId.uuidString)]
            )
            return
        }

        let provider = request.session?.provider ?? request.provider
        let descriptor = ProviderDescriptor(
            id: provider.id,
            kind: provider.kind,
            baseURL: provider.baseURL,
            keychainRef: provider.keychainRef,
            credentials: nil,
            authKind: provider.authKind
        )

        let key = SessionKey(
            capability: .llm,
            providerID: provider.id,
            baseURL: provider.baseURL,
            connectionType: provider.connectionType
        )

        let registry = sessionRegistry
        let factory = capabilityFactory
        let policy = sessionPolicy

        let session: LlmSession
        do {
            session = try await registry.acquire(
                key: key,
                create: { [factory, policy] in
                    let capability = try await factory.make(descriptor)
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
            logger.error(
                "Failed to acquire session",
                metadata: [
                    "conversationId": .string(request.conversationId.uuidString),
                    "error": .string(String(describing: error))
                ]
            )
            throw error
        }

        let inferenceId = idGenerator.next()
        let responseId = request.responseID ?? idGenerator.next()
        let requestId = request.requestID ?? responseId
        let replyToMessageID = request.replyToMessageID ?? requestId

        await inferenceStore.cancel(conversationId: request.conversationId)
        await inferenceStore.setActive(
            conversationId: request.conversationId,
            inferenceId: inferenceId,
            connectionId: request.initiatingConnectionId
        )

        let events = await session.events()
        let eventTask = Task<Void, Never> { [weak self] in
            await self?.consumeEvents(
                events: events,
                sessionKey: key,
                session: session,
                request: request,
                responseId: responseId,
                inferenceId: inferenceId
            )
        }
        await inferenceStore.attachTask(
            conversationId: request.conversationId,
            inferenceId: inferenceId,
            task: eventTask
        )

        let inferenceItem = ConversationItemsCreateEvent.Item(
            text: trimmedPrompt,
            id: requestId
        )

        let inferenceRequest = LlmInferenceRequest(
            conversationID: request.conversationId,
            responseID: responseId,
            requestID: requestId,
            replyToMessageID: replyToMessageID,
            items: [inferenceItem],
            prompt: trimmedPrompt,
            modelID: request.model,
            params: request.params
        )

        do {
            logger.debug(
                "Starting inference",
                metadata: [
                    "conversationId": .string(request.conversationId.uuidString),
                    "responseId": .string(responseId.uuidString),
                    "model": .string(request.model),
                    "hasParams": .stringConvertible(request.params != nil)
                ]
            )
            try await session.createResponse(inferenceRequest)
            logger.debug(
                "Inference started",
                metadata: [
                    "conversationId": .string(request.conversationId.uuidString),
                    "responseId": .string(responseId.uuidString)
                ]
            )
        } catch {
            eventTask.cancel()
            await inferenceStore.clear(conversationId: request.conversationId, inferenceId: inferenceId)
            Task { await registry.release(key: key) }
            await handleImmediateFailure(
                error: error,
                request: request
            )
            throw error
        }
    }
}

private extension InferenceRunner {
    func consumeEvents(
        events: AsyncStream<LlmSessionEvent>,
        sessionKey: SessionKey,
        session _: LlmSession,
        request: InferenceRequest,
        responseId: UUID,
        inferenceId: UUID
    ) async {
        defer {
            Task { await sessionRegistry.release(key: sessionKey) }
        }

        for await event in events {
            await handle(
                event,
                request: request,
                responseId: responseId,
                inferenceId: inferenceId
            )
        }

        await inferenceStore.clear(
            conversationId: request.conversationId,
            inferenceId: inferenceId
        )
    }

    func handle(
        _ event: LlmSessionEvent,
        request: InferenceRequest,
        responseId: UUID,
        inferenceId: UUID
    ) async {
        switch event {
        case .connected,
             .conversationCreated,
             .conversationUpdated,
             .conversationDeleted,
             .providerTagsResponse,
             .unknown:
            break

        case let .conversationItemAdded(payload):
            await handleMessageCreated(payload, request: request)

        case let .responseCreated(payload):
            guard payload.responseID == responseId else { return }
            logger.debug(
                "Response created",
                metadata: [
                    "conversationId": .string(payload.conversationID.uuidString),
                    "responseId": .string(payload.responseID.uuidString)
                ]
            )

        case let .responseCompleted(payload):
            guard payload.responseID == responseId else { return }
            await finalizeCompletion(
                payload: payload,
                request: request,
                inferenceId: inferenceId
            )

        case let .responseFailed(payload):
            guard payload.responseID == responseId else { return }
            await finalizeFailure(
                payload: payload,
                request: request,
                inferenceId: inferenceId
            )

        case let .responseCancelled(payload):
            guard payload.responseID == responseId else { return }
            await finalizeCancellation(
                payload: payload,
                request: request,
                inferenceId: inferenceId
            )

        case let .disconnected(disconnection):
            logger.debug(
                "Session disconnected",
                metadata: [
                    "conversationId": .string(request.conversationId.uuidString),
                    "willRetry": .stringConvertible(disconnection.willRetry)
                ]
            )

        case let .error(errorEvent):
            await handleSessionError(
                errorEvent,
                request: request,
                inferenceId: inferenceId
            )
        }
    }

    func handleMessageCreated(
        _ message: ConversationItemAddedEvent,
        request: InferenceRequest
    ) async {
        guard message.conversationID == request.conversationId else { return }

        let snapshot = MessageSnapshot(
            id: message.messageID,
            conversationId: message.conversationID,
            seq: message.seq,
            isDeleted: message.isDeleted,
            role: message.role,
            text: message.text,
            createdAt: message.createdAt,
            updatedAt: message.updatedAt
        )

        do {
            try await messageRepo.upsert(snapshot)
            try await conversationRepo.markActivity(
                conversationId: message.conversationID,
                at: message.updatedAt
            )
        } catch {
            logger.error(
                "Failed to persist assistant message",
                metadata: [
                    "conversationId": .string(message.conversationID.uuidString),
                    "messageId": .string(message.messageID.uuidString),
                    "error": .string(String(describing: error))
                ]
            )
        }

        do {
            try await eventEmitter.sendMessageCreated(
                MessageDTO(snapshot: snapshot),
                conversationId: message.conversationID,
                initiating: request.initiatingConnectionId
            )
        } catch {
            logger.error(
                "Failed to emit assistant message",
                metadata: [
                    "conversationId": .string(message.conversationID.uuidString),
                    "messageId": .string(message.messageID.uuidString),
                    "error": .string(String(describing: error))
                ]
            )
        }
    }

    func finalizeCompletion(
        payload: ConversationResponseCompletedEvent,
        request: InferenceRequest,
        inferenceId: UUID
    ) async {
        await inferenceStore.clear(
            conversationId: payload.conversationID,
            inferenceId: inferenceId
        )
        await applyConversationState(
            payload.conversationID,
            state: .idle,
            excluding: request.initiatingConnectionId
        )
        logger.debug(
            "Inference completed",
            metadata: [
                "conversationId": .string(payload.conversationID.uuidString),
                "responseId": .string(payload.responseID.uuidString)
            ]
        )
    }

    func finalizeFailure(
        payload: ConversationResponseFailedEvent,
        request: InferenceRequest,
        inferenceId: UUID
    ) async {
        await inferenceStore.clear(
            conversationId: payload.conversationID,
            inferenceId: inferenceId
        )
        await applyConversationState(
            payload.conversationID,
            state: .error(payload.error.message),
            excluding: request.initiatingConnectionId
        )
        await eventEmitter.sendError(
            msg: payload.error.message,
            ws: nil,
            connectionId: request.initiatingConnectionId,
            details: ["conversation_id": payload.conversationID.uuidString]
        )
        logger.error(
            "Inference failed",
            metadata: [
                "conversationId": .string(payload.conversationID.uuidString),
                "responseId": .string(payload.responseID.uuidString),
                "error": .string(payload.error.message)
            ]
        )
    }

    func finalizeCancellation(
        payload: ConversationResponseCancelledEvent,
        request: InferenceRequest,
        inferenceId: UUID
    ) async {
        await inferenceStore.clear(
            conversationId: payload.conversationID,
            inferenceId: inferenceId
        )
        await applyConversationState(
            payload.conversationID,
            state: .idle,
            excluding: request.initiatingConnectionId
        )
        logger.debug(
            "Inference cancelled",
            metadata: [
                "conversationId": .string(payload.conversationID.uuidString),
                "responseId": .string(payload.responseID.uuidString)
            ]
        )
    }

    func handleSessionError(
        _ errorEvent: RealtimeErrorPayload,
        request: InferenceRequest,
        inferenceId: UUID
    ) async {
        await inferenceStore.clear(
            conversationId: request.conversationId,
            inferenceId: inferenceId
        )
        await applyConversationState(
            request.conversationId,
            state: .error(errorEvent.message),
            excluding: request.initiatingConnectionId
        )
        await eventEmitter.sendError(
            msg: errorEvent.message,
            ws: nil,
            connectionId: request.initiatingConnectionId,
            details: ["conversation_id": request.conversationId.uuidString]
        )
        logger.error(
            "Session error",
            metadata: [
                "conversationId": .string(request.conversationId.uuidString),
                "error": .string(errorEvent.message)
            ]
        )
    }

    func handleImmediateFailure(
        error: Error,
        request: InferenceRequest
    ) async {
        let message = error.localizedDescription
        await applyConversationState(
            request.conversationId,
            state: .error(message),
            excluding: request.initiatingConnectionId
        )
        await eventEmitter.sendError(
            msg: message,
            ws: nil,
            connectionId: request.initiatingConnectionId,
            details: ["conversation_id": request.conversationId.uuidString]
        )
        logger.error(
            "Failed to start inference",
            metadata: [
                "conversationId": .string(request.conversationId.uuidString),
                "error": .string(String(describing: error))
            ]
        )
    }

    func applyConversationState(
        _ conversationId: UUID,
        state: ConversationState,
        excluding _: UUID?
    ) async {
        do {
            try await conversationRepo.updateState(conversationId: conversationId, state: state)
            if let snapshot = try await conversationRepo.snapshot(conversationId) {
                await eventEmitter.sendConversationStateChanged(
                    ConversationDTO(snapshot: snapshot),
                    excluding: nil
                )
            }
        } catch {
            logger.error(
                "Failed to apply conversation state",
                metadata: [
                    "conversationId": .string(conversationId.uuidString),
                    "error": .string(String(describing: error))
                ]
            )
        }
    }
}
