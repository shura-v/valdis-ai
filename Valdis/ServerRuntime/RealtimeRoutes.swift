import Foundation
import Vapor
import Logging

final class RealtimeRoutes: @unchecked Sendable {
    private let storage: Storage
    private let selection: SelectionContext
    private let realtime: RealtimeDependencies
    private let workflowSessions: WorkflowSessionsClient
    private let llmCapabilityFactory: LlmCapabilityFactory
    private let sessionPolicy: SessionPolicy
    private var realtimeContext: LlmRealtimeContext { realtime.context }
    private var eventEmitter: any RealtimeEventEmitting { realtime.context.eventEmitter }
    private var inferenceStore: InferenceContextStore { realtime.context.inferenceStore }
    private var clientHub: ClientHub { realtime.clientHub }
    private var socketStore: SocketStore { realtime.socketStore }
    private let logger = Logger(label: "RealtimeRoutes")


    init(
        storage: Storage,
        realtimeDeps: RealtimeDependencies,
        selection: SelectionContext,
        workflowSessions: WorkflowSessionsClient,
        llmCapabilityFactory: LlmCapabilityFactory,
        sessionPolicy: SessionPolicy
    ) {
        self.storage = storage
        self.selection = selection
        self.realtime = realtimeDeps
        self.workflowSessions = workflowSessions
        self.llmCapabilityFactory = llmCapabilityFactory
        self.sessionPolicy = sessionPolicy

        Task<Void, Never> {
            do {
                try await storage.conversations.resetStreamingStates()
            } catch {
                logger.error(
                    "Failed to reset streaming states",
                    metadata: ["error": .string(String(describing: error))]
                )
            }
        }
    }

    func registerConnection(ws: WebSocket) async -> (connectionId: UUID, clientId: UUID) {
        let ids = await clientHub.register()
        await socketStore.set(ws, for: ids.connectionId)
        logger.debug(
            "Registered realtime connection",
            metadata: [
                "connectionId": .string(ids.connectionId.uuidString),
                "clientId": .string(ids.clientId.uuidString)
            ]
        )
        return ids
    }

    func unregisterConnection(connectionId: UUID) async {
        await socketStore.remove(id: connectionId)
        _ = await clientHub.unregister(connectionId: connectionId)
        logger.debug(
            "Unregistered realtime connection",
            metadata: ["connectionId": .string(connectionId.uuidString)]
        )
    }

    func handleInbound(text: String, ws: WebSocket, connectionId: UUID) async {
        do {
            let data = Data(text.utf8)
            let event = try RealtimeEventCodec.decode(data)
            logger.debug(
                "Received realtime event",
                metadata: [
                    "event": .string(type(of: event).eventType.rawValue),
                    "connectionId": .string(connectionId.uuidString)
                ]
            )
            try await handleInbound(event: event, ws: ws, connectionId: connectionId)
        } catch {
            logger.error(
                "Failed to decode inbound event",
                metadata: [
                    "connectionId": .string(connectionId.uuidString),
                    "error": .string(String(describing: error))
                ]
            )
            await eventEmitter.sendError(
                msg: "Failed to decode event",
                ws: ws,
                connectionId: connectionId,
                details: ["error": String(describing: error)]
            )
        }
    }

    private func handleInbound(event: any RealtimeEvent, ws: WebSocket, connectionId: UUID) async throws {
        switch type(of: event).eventType {
        case .conversationCreate:
            guard let ev = event as? ConversationCreateEvent else { return }
            try await handleConversationCreate(ev, ws: ws, connectionId: connectionId)
        case .providerResponseCreate:
            guard let ev = event as? ProviderResponseCreateEvent else { return }
            await handleProviderResponseCreate(ev, connectionId: connectionId)
        case .conversationHistoryRequest:
            guard let ev = event as? ConversationHistoryRequestEvent else { return }
            try await handleHistoryRequest(ev, ws: ws)
        case .conversationSubscribe:
            guard let ev = event as? ConversationSubscribeEvent else { return }
            try await handleConversationSubscribe(ev, connectionId: connectionId, ws: ws)
        case .conversationListRequest:
            guard let ev = event as? ConversationListRequestEvent else { return }
            try await handleConversationListRequest(ev, ws: ws)
        case .conversationRenameRequest:
            guard let ev = event as? ConversationRenameRequestEvent else { return }
            try await handleConversationRename(ev, ws: ws, connectionId: connectionId)
        case .conversationDeleteRequest:
            guard let ev = event as? ConversationDeleteRequestEvent else { return }
            try await handleConversationDelete(ev, ws: ws, connectionId: connectionId)
        case .providerProbeRequest, .providerModelListRequest:
            try await legacyHandle(event: event, ws: ws)
        default:
            logger.debug(
                "No handler for realtime event",
                metadata: ["event": .string(type(of: event).eventType.rawValue)]
            )
            break
        }
    }

    private func legacyHandle(event: any RealtimeEvent, ws: WebSocket) async throws {
        switch type(of: event).eventType {
        case .providerProbeRequest:
            guard let req = event as? ProviderProbeRequestEvent else { return }
            try await handleProbe(req, ws: ws)
        case .providerModelListRequest:
            guard let req = event as? ProviderModelListRequestEvent else { return }
            try await handleModelsList(req, ws: ws)
        default:
            logger.debug(
                "No legacy handler for realtime event",
                metadata: ["event": .string(type(of: event).eventType.rawValue)]
            )
            break
        }
    }

    private func handleConversationCreate(
        _ event: ConversationCreateEvent,
        ws: WebSocket,
        connectionId: UUID
    ) async throws {
        let now = Date()
        logger.debug(
            "Handling conversation create",
            metadata: ["conversationId": .string(event.conversation_id.uuidString)]
        )
        do {
            let conversationId = event.conversation_id
            if let isDeleted = try await storage.conversations.deletionState(for: conversationId) {
                if isDeleted {
                    logger.warning(
                        "Rejecting conversation create for deleted conversation",
                        metadata: ["conversationId": .string(conversationId.uuidString)]
                    )
                    await eventEmitter.sendError(
                        msg: "Conversation has been deleted",
                        ws: ws,
                        connectionId: connectionId,
                        details: [
                            "conversation_id": conversationId.uuidString,
                            "type": RealtimeEventType.conversationCreate.rawValue
                        ]
                    )
                    return
                }
                logger.debug(
                    "Conversation already exists",
                    metadata: ["conversationId": .string(conversationId.uuidString)]
                )
            } else {
                logger.debug(
                    "Creating conversation record",
                    metadata: ["conversationId": .string(conversationId.uuidString)]
                )
                try await storage.conversations.create(
                    id: conversationId,
                    createdAt: now,
                    state: .idle
                )
            }

            let snapshot = try await storage.conversations.snapshot(conversationId)
                ?? ConversationSnapshot(
                    id: conversationId,
                    title: nil,
                    createdAt: now,
                    lastActivityAt: now,
                    state: .idle
                )
            let created = ConversationCreatedEvent(
                conversation_id: conversationId,
                conversation: ConversationDTO(snapshot: snapshot)
            )
            logger.debug(
                "Broadcasting conversation.created",
                metadata: ["conversationId": .string(conversationId.uuidString)]
            )
            try await ws.send(RealtimeEventCodec.encodeString(created))
            await eventEmitter.broadcastToAllConnections(created, excluding: connectionId)
        } catch {
            await eventEmitter.sendError(
                msg: "Failed to create conversation",
                ws: ws,
                connectionId: connectionId,
                details: [
                    "error": String(describing: error),
                    "conversation_id": event.conversation_id.uuidString,
                    "type": RealtimeEventType.conversationCreate.rawValue
                ]
            )
        }
    }

    @MainActor
    func handleProviderResponseCreate(_ event: ProviderResponseCreateEvent, connectionId: UUID) async {
        let conversationId = event.conversation_id
        logger.debug(
            "Handling provider.response.create",
            metadata: [
                "connectionId": .string(connectionId.uuidString),
                "conversationId": .string(conversationId.uuidString),
                "messageCount": .stringConvertible(event.messages.count)
            ]
        )

        guard let provider = selection.llmProvider else {
            await eventEmitter.sendError(
                msg: "LLM provider not selected",
                ws: nil,
                connectionId: connectionId,
                details: [
                    "conversation_id": conversationId.uuidString,
                    "type": RealtimeEventType.providerResponseCreate.rawValue
                ]
            )
            return
        }

        let descriptor = ProviderDescriptor(provider: provider)
        let context = realtimeContext
        let conversationRepo = context.conversationRepo
        let messageRepo = context.messageRepo
        let now = context.dateProvider.now()

        do {
            var conversation = try await conversationRepo.snapshot(conversationId)

            if conversation == nil {
                logger.debug(
                    "Creating placeholder conversation",
                    metadata: ["conversationId": .string(conversationId.uuidString)]
                )
                try await conversationRepo.create(
                    id: conversationId,
                    createdAt: now,
                    state: .idle
                )
                conversation = try await conversationRepo.snapshot(conversationId)
            }

            guard let conversation else {
                await eventEmitter.sendError(
                    msg: "Conversation not found",
                    ws: nil,
                    connectionId: connectionId,
                    details: [
                        "conversation_id": conversationId.uuidString,
                        "type": RealtimeEventType.providerResponseCreate.rawValue
                    ]
                )
                return
            }

            let hadActiveInference = await inferenceStore.hasActiveInference(for: conversationId)
            let isErrorState: Bool
            if case .error = conversation.state {
                isErrorState = true
            } else {
                isErrorState = false
            }

            if event.messages.isEmpty, hadActiveInference, isErrorState == false {
                logger.debug(
                    "Ignoring empty payload while inference active",
                    metadata: ["conversationId": .string(conversationId.uuidString)]
                )
                return
            }

            try await conversationRepo.markActivity(conversationId: conversationId, at: now)

            var createdMessages: [MessageSnapshot] = []
            var ignoredMessageIds: [UUID] = []
            var offset: TimeInterval = 0

            for (index, payload) in event.messages.enumerated() {
                logger.debug(
                    "Processing provider payload",
                    metadata: [
                        "conversationId": .string(conversationId.uuidString),
                        "payloadIndex": .stringConvertible(index + 1),
                        "total": .stringConvertible(event.messages.count),
                        "messageId": .string(payload.id.uuidString)
                    ]
                )

                let trimmed = payload.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard trimmed.isEmpty == false else {
                    continue
                }

                if try await messageRepo.getSnapshot(payload.id) != nil {
                    ignoredMessageIds.append(payload.id)
                    continue
                }

                let createdAt = now.addingTimeInterval(offset)
                let message = MessageSnapshot(
                    id: payload.id,
                    conversationId: conversationId,
                    seq: 0,
                    role: .user,
                    text: trimmed,
                    createdAt: createdAt,
                    updatedAt: createdAt
                )
                try await messageRepo.insert(message)
                createdMessages.append(message)
                offset += 0.001
            }

            for ignored in ignoredMessageIds {
                await eventEmitter.sendConversationMessageIgnored(id: ignored, connectionId: connectionId)
            }

            if createdMessages.isEmpty == false {
                let userDTOs = createdMessages.map { MessageDTO(snapshot: $0) }
                for dto in userDTOs {
                    try await eventEmitter.sendConversationMessageCreated(
                        dto,
                        conversationId: conversationId,
                        initiating: connectionId
                    )
                }
            } else {
                logger.debug(
                    "No new provider messages created",
                    metadata: ["conversationId": .string(conversationId.uuidString)]
                )
                if hadActiveInference {
                    logger.debug(
                        "Active inference already in progress",
                        metadata: ["conversationId": .string(conversationId.uuidString)]
                    )
                    return
                }
            }

            if hadActiveInference {
                logger.debug(
                    "Cancelling existing inference",
                    metadata: ["conversationId": .string(conversationId.uuidString)]
                )
                await inferenceStore.cancel(conversationId: conversationId)
            }

            let prompt = Self.composePrompt(from: event.messages)
            guard prompt.isEmpty == false else {
                logger.warning(
                    "Prompt empty after normalization",
                    metadata: ["conversationId": .string(conversationId.uuidString)]
                )
                return
            }

            let inferenceId = context.idGenerator.next()
            let responseId = inferenceId

            await inferenceStore.setActive(conversationId: conversationId, inferenceId: inferenceId)
            await applyConversationState(conversationId, state: .streaming, context: context)

            Task.detached { [weak self] in
                await self?.runServerInference(
                    descriptor: descriptor,
                    conversationId: conversationId,
                    prompt: prompt,
                    model: event.model,
                    params: event.params,
                    responseId: responseId,
                    inferenceId: inferenceId,
                    connectionId: connectionId,
                    context: context
                )
            }

            logger.debug(
                "Server-backed inference dispatched",
                metadata: [
                    "conversationId": .string(conversationId.uuidString),
                    "inferenceId": .string(inferenceId.uuidString)
                ]
            )
        } catch {
            logger.error(
                "Failed to handle provider.response.create",
                metadata: [
                    "conversationId": .string(conversationId.uuidString),
                    "error": .string(String(describing: error))
                ]
            )
            await eventEmitter.sendError(
                msg: "Failed to handle provider.response.create",
                ws: nil,
                connectionId: connectionId,
                details: [
                    "conversation_id": conversationId.uuidString,
                    "type": RealtimeEventType.providerResponseCreate.rawValue,
                    "error": String(describing: error)
                ]
            )
        }
    }


    private func handleHistoryRequest(_ event: ConversationHistoryRequestEvent, ws: WebSocket) async throws {
        do {
            let snapshots = try await storage.messages.messages(
                since: event.since_seq,
                conversationId: event.conversation_id
            )
            let dto = snapshots.map(MessageDTO.init)
            let result = ConversationHistoryResponseEvent(
                request_id: event.request_id,
                conversation_id: event.conversation_id,
                messages: dto
            )
            logger.debug(
                "Sending conversation history response",
                metadata: [
                    "requestId": .string(event.request_id.uuidString),
                    "conversationId": .string(event.conversation_id.uuidString)
                ]
            )
            try await ws.send(RealtimeEventCodec.encodeString(result))
        } catch {
            await eventEmitter.sendError(
                msg: "Failed to load history",
                ws: ws,
                connectionId: nil,
                details: [
                    "conversation_id": event.conversation_id.uuidString,
                    "since_seq": event.since_seq.map(String.init) ?? "nil",
                    "type": RealtimeEventType.conversationHistoryRequest.rawValue,
                    "request_id": event.request_id.uuidString
                ]
            )
        }
    }

    private func handleConversationListRequest(_ event: ConversationListRequestEvent, ws: WebSocket) async throws {
        do {
            let snapshots = try await storage.conversations.listOrderedByActivity()
            let dto = snapshots.map(ConversationDTO.init)
            let result = ConversationListResponseEvent(
                request_id: event.request_id,
                conversations: dto
            )
            logger.debug(
                "Sending conversation list response",
                metadata: ["requestId": .string(event.request_id.uuidString)]
            )
            try await ws.send(RealtimeEventCodec.encodeString(result))
        } catch {
            await eventEmitter.sendError(
                msg: "Failed to list conversations",
                ws: ws,
                connectionId: nil,
                details: [
                    "error": String(describing: error),
                    "request_id": event.request_id.uuidString,
                    "type": RealtimeEventType.conversationListRequest.rawValue
                ]
            )
        }
    }

    private func handleConversationRename(
        _ event: ConversationRenameRequestEvent,
        ws: WebSocket,
        connectionId: UUID
    ) async throws {
        do {
            let trimmed = event.title?.trimmingCharacters(in: .whitespacesAndNewlines)
            let normalized = (trimmed?.isEmpty == true) ? nil : trimmed
            guard let snapshot = try await storage.conversations.rename(event.conversation_id, title: normalized) else {
                await eventEmitter.sendError(
                    msg: "Conversation not found",
                    ws: ws,
                    connectionId: connectionId,
                    details: ["conversation_id": event.conversation_id.uuidString]
                )
                return
            }
            let dto = ConversationDTO(snapshot: snapshot)
            let updated = ConversationUpdatedEvent(conversation_id: snapshot.id, conversation: dto)
            logger.debug(
                "Sending conversation updated",
                metadata: [
                    "connectionId": .string(connectionId.uuidString),
                    "conversationId": .string(snapshot.id.uuidString)
                ]
            )
            try await ws.send(RealtimeEventCodec.encodeString(updated))
            await eventEmitter.broadcastToAllConnections(updated, excluding: connectionId)
        } catch {
            await eventEmitter.sendError(
                msg: "Failed to rename conversation",
                ws: ws,
                connectionId: connectionId,
                details: [
                    "error": String(describing: error),
                    "conversation_id": event.conversation_id.uuidString,
                    "type": RealtimeEventType.conversationRenameRequest.rawValue
                ]
            )
        }
    }

    private func handleConversationDelete(
        _ event: ConversationDeleteRequestEvent,
        ws: WebSocket,
        connectionId: UUID
    ) async throws {
        do {
            let conversationId = event.conversation_id
            // Step: Cancel any active inference before removing conversation data.
            await inferenceStore.cancel(conversationId: conversationId)

            guard let snapshot = try await storage.conversations.delete(conversationId) else {
                await eventEmitter.sendError(
                    msg: "Conversation not found",
                    ws: ws,
                    connectionId: connectionId,
                    details: ["conversation_id": conversationId.uuidString]
                )
                return
            }
            try await storage.messages.deleteConversation(snapshot.id)
            let subscribers = await clientHub.subscribers(for: snapshot.id)
            if subscribers.isEmpty == false {
                for subscriber in subscribers {
                    _ = await clientHub.updateSubscription(connectionId: subscriber, conversationId: nil)
                }
            }
            let deleted = ConversationDeletedEvent(conversation_id: snapshot.id)
            logger.debug(
                "Sending conversation deleted",
                metadata: [
                    "connectionId": .string(connectionId.uuidString),
                    "conversationId": .string(snapshot.id.uuidString)
                ]
            )
            try await ws.send(RealtimeEventCodec.encodeString(deleted))
            await eventEmitter.broadcastToAllConnections(deleted, excluding: connectionId)
        } catch {
            await eventEmitter.sendError(
                msg: "Failed to delete conversation",
                ws: ws,
                connectionId: connectionId,
                details: [
                    "error": String(describing: error),
                    "conversation_id": event.conversation_id.uuidString,
                    "type": RealtimeEventType.conversationDeleteRequest.rawValue
                ]
            )
        }
    }

    private func handleConversationSubscribe(_ event: ConversationSubscribeEvent, connectionId: UUID, ws _: WebSocket) async throws {
        _ = await clientHub.updateSubscription(connectionId: connectionId, conversationId: event.conversation_id)
        if let conversationId = event.conversation_id, let after = event.after_seq {
            let snapshots = try await storage.messages.messages(since: after, conversationId: conversationId)
            if snapshots.isEmpty == false {
                for snapshot in snapshots {
                    try await eventEmitter.sendConversationMessageCreated(MessageDTO(snapshot: snapshot), conversationId: conversationId, initiating: connectionId)
                }
            }
        }
    }

    @MainActor
    private func handleProbe(_ req: ProviderProbeRequestEvent, ws: WebSocket) async throws {
        guard let capability = Capability(rawValue: req.capability) else {
            await eventEmitter.sendError(
                msg: "Unsupported capability",
                ws: ws,
                connectionId: nil,
                details: [
                    "capability": req.capability,
                    "request_id": req.request_id
                ]
            )
            return
        }

        switch capability {
        case .llm:
            guard let providerInstance = selection.llmProvider else {
                await eventEmitter.sendError(
                    msg: "LLM provider not selected",
                    ws: ws,
                    connectionId: nil,
                    details: [
                        "capability": req.capability,
                        "request_id": req.request_id
                    ]
                )
                return
            }

            do {
                let descriptor = ProviderDescriptor(provider: providerInstance)
                let session = try await workflowSessions.resolveLLM(
                    WorkflowLLMSessionRequest(
                        descriptor: descriptor,
                        secretOverride: nil
                    )
                )
                try await session.probeConnection()
                let out = ProviderProbeResponseEvent(
                    request_id: req.request_id,
                    capability: req.capability,
                    ok: true
                )
                logger.debug(
                    "Sending provider probe response",
                    metadata: ["requestId": .string(req.request_id)]
                )
                try await ws.send(RealtimeEventCodec.encodeString(out))
            } catch {
                await eventEmitter.sendError(
                    msg: "Probe failed",
                    ws: ws,
                    connectionId: nil,
                    details: [
                        "capability": req.capability,
                        "request_id": req.request_id,
                        "error": String(describing: error)
                    ]
                )
            }
        case .stt, .tts:
            let out = ProviderProbeResponseEvent(
                request_id: req.request_id,
                capability: req.capability,
                ok: true
            )
            logger.debug(
                "Sending provider probe response",
                metadata: ["requestId": .string(req.request_id)]
            )
            try await ws.send(RealtimeEventCodec.encodeString(out))
        case .history:
            let out = ProviderProbeResponseEvent(
                request_id: req.request_id,
                capability: req.capability,
                ok: true
            )
            logger.debug(
                "Sending provider probe response",
                metadata: ["requestId": .string(req.request_id), "capability": .string(req.capability)]
            )
            try await ws.send(RealtimeEventCodec.encodeString(out))
        }
    }

    @MainActor
    private func handleModelsList(_ req: ProviderModelListRequestEvent, ws: WebSocket) async throws {
        do {
            let models: [String]
            if let provider = selection.llmProvider {
                let descriptor = ProviderDescriptor(provider: provider)
                let session = try await workflowSessions.resolveLLM(
                    WorkflowLLMSessionRequest(
                        descriptor: descriptor,
                        secretOverride: nil
                    )
                )
                models = try await session.listModels()
            } else {
                models = []
            }
            let out = ProviderModelListResponseEvent(
                request_id: req.request_id,
                data: models.map { ModelInfo(id: $0) }
            )
            logger.debug(
                "Sending provider model list response",
                metadata: [
                    "requestId": .string(req.request_id),
                    "modelCount": .stringConvertible(models.count)
                ]
            )
            try await ws.send(RealtimeEventCodec.encodeString(out))
        } catch {
            await eventEmitter.sendError(
                msg: "Failed to load models",
                ws: ws,
                connectionId: nil,
                details: ["error": String(describing: error)]
            )
        }
    }
}

private extension RealtimeRoutes {
    static func composePrompt(from messages: [ProviderResponseCreateEvent.Message]) -> String {
        messages
            .map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.isEmpty == false }
            .joined(separator: "\n\n")
    }

    func runServerInference(
        descriptor: ProviderDescriptor,
        conversationId: UUID,
        prompt: String,
        model: String,
        params: LLMParams?,
        responseId: UUID,
        inferenceId: UUID,
        connectionId: UUID,
        context: LlmRealtimeContext
    ) async {
        do {
            let capability = try await llmCapabilityFactory.make(descriptor)
            let session = LlmSession(
                descriptor: descriptor,
                capability: capability,
                policy: sessionPolicy
            )

            let events = session.events()
            let eventTask = Task<Void, Never> { [weak self] in
                await self?.consumeSessionEvents(
                    events: events,
                    session: session,
                    conversationId: conversationId,
                    responseId: responseId,
                    inferenceId: inferenceId,
                    connectionId: connectionId,
                    context: context
                )
            }

            await context.inferenceStore.attachTask(
                conversationId: conversationId,
                inferenceId: inferenceId,
                task: eventTask
            )

            let request = LlmInferenceRequest(
                conversationID: conversationId,
                responseID: responseId,
                prompt: prompt,
                modelID: model,
                params: params
            )

            do {
                try await session.createResponse(request)
            } catch {
                eventTask.cancel()
                await context.inferenceStore.clear(conversationId: conversationId, inferenceId: inferenceId)
                await applyConversationState(conversationId, state: .error(error.localizedDescription), context: context)
                await context.eventEmitter.sendError(
                    msg: "Failed to start inference",
                    ws: nil,
                    connectionId: connectionId,
                    details: [
                        "conversation_id": conversationId.uuidString,
                        "error": String(describing: error)
                    ]
                )
                logger.error(
                    "Failed to start server inference",
                    metadata: [
                        "conversationId": .string(conversationId.uuidString),
                        "error": .string(String(describing: error))
                    ]
                )
                await session.teardown()
            }
        } catch {
            await context.inferenceStore.clear(conversationId: conversationId, inferenceId: inferenceId)
            await applyConversationState(conversationId, state: .error(error.localizedDescription), context: context)
            await context.eventEmitter.sendError(
                msg: "Failed to prepare inference",
                ws: nil,
                connectionId: connectionId,
                details: [
                    "conversation_id": conversationId.uuidString,
                    "error": String(describing: error)
                ]
            )
            logger.error(
                "Failed to create server-backed capability",
                metadata: [
                    "conversationId": .string(conversationId.uuidString),
                    "error": .string(String(describing: error))
                ]
            )
        }
    }

    func consumeSessionEvents(
        events: AsyncStream<LlmSessionEvent>,
        session: LlmSession,
        conversationId: UUID,
        responseId: UUID,
        inferenceId: UUID,
        connectionId: UUID,
        context: LlmRealtimeContext
    ) async {
        defer {
            Task { await session.teardown() }
        }

        for await event in events {
            await handleSessionEvent(
                event,
                conversationId: conversationId,
                responseId: responseId,
                inferenceId: inferenceId,
                connectionId: connectionId,
                context: context
            )
        }

        await context.inferenceStore.clear(
            conversationId: conversationId,
            inferenceId: inferenceId
        )
    }

    func handleSessionEvent(
        _ event: LlmSessionEvent,
        conversationId: UUID,
        responseId: UUID,
        inferenceId: UUID,
        connectionId: UUID,
        context: LlmRealtimeContext
    ) async {
        switch event {
        case .connected, .providerModelListResponse, .unknown:
            break
        case .disconnected(let disconnection):
            logger.debug(
                "Session disconnected",
                metadata: [
                    "conversationId": .string(conversationId.uuidString),
                    "willRetry": .stringConvertible(disconnection.willRetry)
                ]
            )
        case .messageCreated(let message):
            await handleMessageCreated(
                message,
                connectionId: connectionId,
                context: context
            )
        case .responseCreated(let created):
            guard created.responseID == responseId else { return }
            logger.debug(
                "Response created",
                metadata: [
                    "conversationId": .string(created.conversationID.uuidString),
                    "responseId": .string(created.responseID.uuidString)
                ]
            )
        case .responseCompleted(let completed):
            guard completed.responseID == responseId else { return }
            await finalizeCompletion(
                payload: completed,
                inferenceId: inferenceId,
                context: context
            )
        case .responseFailed(let failed):
            guard failed.responseID == responseId else { return }
            await finalizeFailure(
                payload: failed,
                inferenceId: inferenceId,
                connectionId: connectionId,
                context: context
            )
        case .responseCancelled(let cancelled):
            guard cancelled.responseID == responseId else { return }
            await finalizeCancellation(
                payload: cancelled,
                inferenceId: inferenceId,
                context: context
            )
        case .error(let errorEvent):
            await handleSessionError(
                errorEvent,
                conversationId: conversationId,
                inferenceId: inferenceId,
                connectionId: connectionId,
                context: context
            )
        }
    }

    func handleMessageCreated(
        _ message: ServerBackedLLMMessageCreatedEvent,
        connectionId: UUID,
        context: LlmRealtimeContext
    ) async {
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
            try await context.messageRepo.upsert(snapshot)
            try await context.conversationRepo.markActivity(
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
            try await context.eventEmitter.sendConversationMessageCreated(
                MessageDTO(snapshot: snapshot),
                conversationId: message.conversationID,
                initiating: connectionId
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
        payload: ServerBackedLLMResponseCompletedEvent,
        inferenceId: UUID,
        context: LlmRealtimeContext
    ) async {
        logger.debug(
            "Response completed",
            metadata: [
                "conversationId": .string(payload.conversationID.uuidString),
                "responseId": .string(payload.responseID.uuidString)
            ]
        )
        await context.inferenceStore.clear(
            conversationId: payload.conversationID,
            inferenceId: inferenceId
        )
        do {
            try await context.conversationRepo.markActivity(
                conversationId: payload.conversationID,
                at: payload.updatedAt
            )
        } catch {
            logger.error(
                "Failed to mark activity after completion",
                metadata: [
                    "conversationId": .string(payload.conversationID.uuidString),
                    "error": .string(String(describing: error))
                ]
            )
        }
        await applyConversationState(
            payload.conversationID,
            state: .idle,
            context: context
        )
    }

    func finalizeFailure(
        payload: ServerBackedLLMResponseFailedEvent,
        inferenceId: UUID,
        connectionId: UUID,
        context: LlmRealtimeContext
    ) async {
        logger.error(
            "Response failed",
            metadata: [
                "conversationId": .string(payload.conversationID.uuidString),
                "responseId": .string(payload.responseID.uuidString),
                "error": .string(payload.error.message)
            ]
        )
        await context.inferenceStore.clear(
            conversationId: payload.conversationID,
            inferenceId: inferenceId
        )
        await applyConversationState(
            payload.conversationID,
            state: .error(payload.error.message),
            context: context
        )
        var details = payload.error.details
        details["conversation_id"] = payload.conversationID.uuidString
        await context.eventEmitter.sendError(
            msg: payload.error.message,
            ws: nil,
            connectionId: connectionId,
            details: details
        )
    }

    func finalizeCancellation(
        payload: ServerBackedLLMResponseCancelledEvent,
        inferenceId: UUID,
        context: LlmRealtimeContext
    ) async {
        logger.debug(
            "Response cancelled",
            metadata: [
                "conversationId": .string(payload.conversationID.uuidString),
                "responseId": .string(payload.responseID.uuidString)
            ]
        )
        await context.inferenceStore.clear(
            conversationId: payload.conversationID,
            inferenceId: inferenceId
        )
        await applyConversationState(
            payload.conversationID,
            state: .idle,
            context: context
        )
    }

    func handleSessionError(
        _ error: ServerBackedErrorEvent,
        conversationId: UUID,
        inferenceId: UUID,
        connectionId: UUID,
        context: LlmRealtimeContext
    ) async {
        logger.error(
            "Session reported error",
            metadata: [
                "conversationId": .string(conversationId.uuidString),
                "error": .string(error.message)
            ]
        )
        await context.inferenceStore.clear(
            conversationId: conversationId,
            inferenceId: inferenceId
        )
        await applyConversationState(
            conversationId,
            state: .error(error.message),
            context: context
        )
        var details = error.details
        details["conversation_id"] = conversationId.uuidString
        await context.eventEmitter.sendError(
            msg: error.message,
            ws: nil,
            connectionId: connectionId,
            details: details
        )
    }

    func applyConversationState(
        _ conversationId: UUID,
        state: ConversationState,
        context: LlmRealtimeContext
    ) async {
        do {
            try await context.conversationRepo.updateState(
                conversationId: conversationId,
                state: state
            )
            if let snapshot = try await context.conversationRepo.snapshot(conversationId) {
                let dto = ConversationDTO(snapshot: snapshot)
                await context.eventEmitter.sendConversationStateChanged(dto, excluding: nil)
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
