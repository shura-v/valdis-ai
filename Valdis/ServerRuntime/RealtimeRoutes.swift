import Foundation
import Vapor
import Logging

final class RealtimeRoutes: @unchecked Sendable {
    private let storage: Storage
    private let realtime: RealtimeDependencies
    private let localMessageFacet: LocalMessageFacetClient
    private var realtimeContext: LlmRealtimeContext { realtime.context }
    private var eventEmitter: any RealtimeEventEmitting { realtime.context.eventEmitter }
    private var inferenceStore: InferenceContextStore { realtime.context.inferenceStore }
    private var clientHub: ClientHub { realtime.clientHub }
    private var socketStore: SocketStore { realtime.socketStore }
    private var capabilitySessions: CapabilitySessionsClient { realtime.context.capabilitySessions }
    private let logger = Logger(label: "RealtimeRoutes")
    @MainActor private var processedItemRequestIDs: [UUID: Set<UUID>] = [:]
    @MainActor private var processedResponseRequestIDs: [UUID: Set<UUID>] = [:]
    private let beforeDisconnectRegistry = BeforeDisconnectRegistry()
    private var inferenceDisconnectToken: UUID?
    private var capabilityDisconnectToken: DisconnectHookToken?
    private var capabilityDisconnectWatcher: Task<Void, Never>?


    init(
        storage: Storage,
        realtimeDeps: RealtimeDependencies,
        localMessageFacet: LocalMessageFacetClient
    ) {
        self.storage = storage
        self.realtime = realtimeDeps
        self.localMessageFacet = localMessageFacet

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

        Task { [weak self] in
            guard let self else { return }
            let token = await self.beforeDisconnectRegistry.add { [weak self] connectionId in
                guard let self else { return }
                await self.localMessageFacet.cancelActiveForConnection(connectionId)
            }
            self.inferenceDisconnectToken = token
        }

        capabilityDisconnectWatcher = Task { [weak self] in
            guard let self else { return }
            let stream = self.capabilitySessions.observe(.llm)
            for await state in stream {
                await self.handleSessionStateChange(state)
            }
        }
    }

    deinit {
        if let token = inferenceDisconnectToken {
            Task { [beforeDisconnectRegistry] in
                await beforeDisconnectRegistry.remove(token)
            }
        }
        if let capabilityDisconnectToken {
            Task { [capabilitySessions] in
                await capabilitySessions.removeBeforeDisconnectHook(capabilityDisconnectToken)
            }
        }
        capabilityDisconnectWatcher?.cancel()
    }

    @MainActor
    func handleConversationResponseCreate(_ event: ConversationResponseCreateEvent, connectionId: UUID) async {
        let conversationId = event.conversation_id
        logger.debug(
            "Handling conversation.response.create",
            metadata: [
                "connectionId": .string(connectionId.uuidString),
                "conversationId": .string(conversationId.uuidString),
                "requestId": .string(event.request_id.uuidString),
                "responseId": .string(event.response_id.uuidString)
            ]
        )

        if processedResponseRequestIDs[conversationId, default: []].contains(event.request_id) {
            logger.debug(
                "Ignoring duplicate conversation.response.create",
                metadata: [
                    "connectionId": .string(connectionId.uuidString),
                    "conversationId": .string(conversationId.uuidString),
                    "requestId": .string(event.request_id.uuidString)
                ]
            )
            return
        }

        guard let sessionState = await validateActiveLlmState(
            connectionId: connectionId,
            eventType: .conversationResponseCreate,
            conversationId: conversationId,
            requestId: event.request_id,
            responseId: event.response_id
        ) else { return }

        var responseIds = processedResponseRequestIDs[conversationId, default: []]
        responseIds.insert(event.request_id)
        if responseIds.count > 32, let first = responseIds.first {
            responseIds.remove(first)
        }
        processedResponseRequestIDs[conversationId] = responseIds

        let request = LocalMessageRequest(
            session: sessionState,
            conversationID: conversationId,
            items: [],
            model: event.model,
            params: event.params,
            source: .realtime(connectionId: connectionId),
            replyTo: event.reply_to,
            requestID: event.request_id,
            responseID: event.response_id
        )

        do {
            try await localMessageFacet.startResponse(request)
        } catch {
            logger.error(
                "Failed to start local inference",
                metadata: [
                    "conversationId": .string(conversationId.uuidString),
                    "responseId": .string(event.response_id.uuidString),
                    "error": .string(String(describing: error))
                ]
            )
            await eventEmitter.sendError(
                msg: error.localizedDescription,
                ws: nil,
                connectionId: connectionId,
                details: [
                    "conversation_id": conversationId.uuidString,
                    "type": RealtimeEventType.conversationResponseCreate.rawValue
                ]
            )
        }
    }

    func registerConnection(ws: WebSocket) async -> (connectionId: UUID, clientId: UUID) {
        let ids = await clientHub.register()
        await socketStore.set(ws, for: ids.connectionId)
        let activeConnections = await clientHub.connectionCount()
        logger.debug(
            "Registered realtime connection",
            metadata: [
                "connectionId": .string(ids.connectionId.uuidString),
                "clientId": .string(ids.clientId.uuidString),
                "activeConnections": .stringConvertible(activeConnections)
            ]
        )
        return ids
    }

    func unregisterConnection(connectionId: UUID) async {
        await beforeDisconnectRegistry.notify(connectionId: connectionId)
        await socketStore.remove(id: connectionId)
        _ = await clientHub.unregister(connectionId: connectionId)
        let activeConnections = await clientHub.connectionCount()
        logger.debug(
            "Unregistered realtime connection",
            metadata: [
                "connectionId": .string(connectionId.uuidString),
                "activeConnections": .stringConvertible(activeConnections)
            ]
        )
    }

    @discardableResult
    func addBeforeDisconnectHandler(
        _ handler: @escaping @Sendable (UUID) async -> Void
    ) async -> UUID {
        await beforeDisconnectRegistry.add(handler)
    }

    func removeBeforeDisconnectHandler(_ token: UUID) async {
        await beforeDisconnectRegistry.remove(token)
    }

    func notifyBeforeDisconnect(connectionId: UUID) async {
        await beforeDisconnectRegistry.notify(connectionId: connectionId)
    }

    func handleInbound(text: String, ws: WebSocket, connectionId: UUID) async {
        do {
            let data = Data(text.utf8)
            let event = try RealtimeEventCodec.decode(data)
            try await handleInbound(event: event, ws: ws, connectionId: connectionId)
        } catch {
            let previewLimit = 2048
            let envelopePreview = String(text.prefix(previewLimit))
            logger.error(
                "Failed to decode inbound event",
                metadata: [
                    "connectionId": .string(connectionId.uuidString),
                    "error": .string(String(describing: error)),
                    "envelope": .string(envelopePreview)
                ]
            )

            let errorEvent = ErrorEvent(
                error: RealtimeErrorPayload(
                    message: "Failed to decode event",
                    details: [
                        "error": String(describing: error),
                        "envelope": envelopePreview
                    ]
                )
            )
            try? await ws.emit(
                errorEvent,
                logger: logger,
                metadata: ["connectionId": .string(connectionId.uuidString)]
            )
        }
    }

    private func handleInbound(event: any RealtimeEvent, ws: WebSocket, connectionId: UUID) async throws {
        switch type(of: event).eventType {
        case .conversationItemsCreate:
            guard let ev = event as? ConversationItemsCreateEvent else { return }
            await handleConversationItemsCreate(ev, connectionId: connectionId)
        case .conversationResponseCreate:
            guard let ev = event as? ConversationResponseCreateEvent else { return }
            await handleConversationResponseCreate(ev, connectionId: connectionId)
        case .conversationHistoryRequest:
            guard let ev = event as? ConversationHistoryRequestEvent else { return }
            try await handleHistoryRequest(ev, ws: ws)
        case .historySyncRequest:
            guard let ev = event as? HistorySyncRequestEvent else { return }
            try await handleHistorySyncRequest(ev, ws: ws)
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
        case .providerProbeRequest:
            guard let req = event as? ProviderProbeRequestEvent else { return }
            try await handleProbe(req, ws: ws)
        case .providerTagsRequest:
            guard let req = event as? ProviderTagsRequestEvent else { return }
            try await handleTagsRequest(req, ws: ws)
        default:
            logger.info(
                "No handler for realtime event",
                metadata: ["event": .string(type(of: event).eventType.rawValue)]
            )
            break
        }
    }

    @MainActor
    func handleConversationItemsCreate(_ event: ConversationItemsCreateEvent, connectionId: UUID) async {
        let conversationId = event.conversation_id
        logger.debug(
            "Handling conversation.items.create",
            metadata: [
                "connectionId": .string(connectionId.uuidString),
                "conversationId": .string(conversationId.uuidString),
                "itemCount": .stringConvertible(event.items.count),
                "requestId": .string(event.request_id.uuidString)
            ]
        )

        if processedItemRequestIDs[conversationId, default: []].contains(event.request_id) {
            logger.debug(
                "Ignoring duplicate conversation.items.create",
                metadata: [
                    "connectionId": .string(connectionId.uuidString),
                    "conversationId": .string(conversationId.uuidString),
                    "requestId": .string(event.request_id.uuidString)
                ]
            )
            return
        }
        guard let sessionState = await capabilitySessions.current(.llm) else {
            await emitSessionError(
                .notSelected,
                connectionId: connectionId,
                conversationId: conversationId,
                eventType: .conversationItemsCreate,
                requestId: event.request_id,
                responseId: nil
            )
            return
        }

        guard let provider = sessionState.provider else {
            await emitSessionError(
                .notSelected,
                connectionId: connectionId,
                conversationId: conversationId,
                eventType: .conversationItemsCreate,
                requestId: event.request_id,
                responseId: nil
            )
            return
        }

        if provider.conversationAuthority.isServerBacked {
            await emitSessionError(
                .serverBackedProvider(provider.providerKind),
                connectionId: connectionId,
                conversationId: conversationId,
                eventType: .conversationItemsCreate,
                requestId: event.request_id,
                responseId: nil
            )
            return
        }

        if sessionState.phase == .failed {
            await emitSessionError(
                .notReady(sessionState.phase),
                connectionId: connectionId,
                conversationId: conversationId,
                eventType: .conversationItemsCreate,
                requestId: event.request_id,
                responseId: nil
            )
            return
        }

        var requestIDs = processedItemRequestIDs[conversationId, default: []]
        requestIDs.insert(event.request_id)
        if requestIDs.count > 32 {
            if let first = requestIDs.first {
                requestIDs.remove(first)
            }
        }
        processedItemRequestIDs[conversationId] = requestIDs

        let request = LocalMessageRequest(
            session: sessionState,
            conversationID: conversationId,
            items: event.items,
            model: nil,
            params: nil,
            source: .realtime(connectionId: connectionId),
            requestID: event.request_id,
            responseID: nil
        )

        do {
            try await localMessageFacet.ingest(request)
        } catch {
            logger.error(
                "Local facet failed",
                metadata: [
                    "conversationId": .string(conversationId.uuidString),
                    "error": .string(String(describing: error))
                ]
            )
            await eventEmitter.sendError(
                msg: error.localizedDescription,
                ws: nil,
                connectionId: connectionId,
                details: [
                    "conversation_id": conversationId.uuidString,
                    "type": RealtimeEventType.conversationItemsCreate.rawValue
                ]
            )
            return
        }

        guard let responseEnvelope = event.create_response else {
            logger.info(
                "conversation.items.create missing create_response payload",
                metadata: [
                    "connectionId": .string(connectionId.uuidString),
                    "conversationId": .string(conversationId.uuidString),
                    "requestId": .string(event.request_id.uuidString)
                ]
            )
            return
        }

        await startResponse(
            responseEnvelope,
            for: event,
            sessionState: sessionState,
            connectionId: connectionId
        )
    }

    @MainActor
    private func startResponse(
        _ envelope: ConversationItemsCreateEvent.ResponseEnvelope,
        for event: ConversationItemsCreateEvent,
        sessionState: SessionState,
        connectionId: UUID
    ) async {
        let conversationId = event.conversation_id
        if processedResponseRequestIDs[conversationId, default: []].contains(event.request_id) {
            logger.debug(
                "Ignoring duplicate conversation.items.create response payload",
                metadata: [
                    "connectionId": .string(connectionId.uuidString),
                    "conversationId": .string(conversationId.uuidString),
                    "requestId": .string(event.request_id.uuidString)
                ]
            )
            return
        }

        var responseIds = processedResponseRequestIDs[conversationId, default: []]
        responseIds.insert(event.request_id)
        if responseIds.count > 32, let first = responseIds.first {
            responseIds.remove(first)
        }
        processedResponseRequestIDs[conversationId] = responseIds

        let request = LocalMessageRequest(
            session: sessionState,
            conversationID: conversationId,
            items: [],
            model: envelope.model,
            params: envelope.params,
            source: .realtime(connectionId: connectionId),
            replyTo: envelope.reply_to,
            requestID: event.request_id,
            responseID: envelope.response_id
        )

        do {
            try await localMessageFacet.startResponse(request)
        } catch {
            logger.error(
                "Failed to start local inference from conversation.items.create",
                metadata: [
                    "conversationId": .string(conversationId.uuidString),
                    "responseId": .string(envelope.response_id.uuidString),
                    "error": .string(String(describing: error))
                ]
            )
            await eventEmitter.sendError(
                msg: error.localizedDescription,
                ws: nil,
                connectionId: connectionId,
                details: [
                    "conversation_id": conversationId.uuidString,
                    "type": RealtimeEventType.conversationItemsCreate.rawValue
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
            try await ws.emit(
                result,
                logger: logger,
                metadata: [
                    "requestId": .string(event.request_id.uuidString),
                    "conversationId": .string(event.conversation_id.uuidString)
                ]
            )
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

    private func handleHistorySyncRequest(_ event: HistorySyncRequestEvent, ws: WebSocket) async throws {
        let conversationId = event.conversation_id
        do {
            try await ensureConversationExists(for: event)

            var latestAppliedTimestamp: Date?
            for message in event.messages {
                let didUpdate = try await upsertIncomingHistoryMessageIfNewer(message)
                if didUpdate {
                    if let current = latestAppliedTimestamp {
                        latestAppliedTimestamp = max(current, message.updatedAt)
                    } else {
                        latestAppliedTimestamp = message.updatedAt
                    }
                }
            }

            if let latestAppliedTimestamp {
                try await storage.conversations.markActivity(
                    conversationId: conversationId,
                    at: latestAppliedTimestamp
                )
            }

            let snapshots = try await storage.messages.historySnapshots(conversationId: conversationId)
            var responseCursor = event.cursor
            var outgoing: [MessageSnapshot] = []

            for snapshot in snapshots {
                let candidate = HistorySyncCursor(
                    lastUpdatedAt: snapshot.updatedAt,
                    lastMessageID: snapshot.id
                )
                if candidate.isLexicographicallyAfter(event.cursor) {
                    outgoing.append(snapshot)
                }
                if candidate.isLexicographicallyAfter(responseCursor) {
                    responseCursor = candidate
                }
            }

            let response = HistorySyncResponseEvent(
                request_id: event.request_id,
                conversation_id: conversationId,
                cursor: responseCursor,
                messages: outgoing
            )

            try await ws.emit(
                response,
                logger: logger,
                metadata: [
                    "requestId": .string(event.request_id.uuidString),
                    "conversationId": .string(conversationId.uuidString),
                    "outgoing": .stringConvertible(outgoing.count)
                ]
            )
        } catch {
            logger.error(
                "Failed to sync history",
                metadata: [
                    "conversationId": .string(conversationId.uuidString),
                    "requestId": .string(event.request_id.uuidString),
                    "error": .string(String(describing: error))
                ]
            )
            await eventEmitter.sendError(
                msg: "Failed to sync history",
                ws: ws,
                connectionId: nil,
                details: [
                    "conversation_id": conversationId.uuidString,
                    "type": RealtimeEventType.historySyncRequest.rawValue,
                    "request_id": event.request_id.uuidString,
                    "error": String(describing: error)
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
            try await ws.emit(
                result,
                logger: logger,
                metadata: ["requestId": .string(event.request_id.uuidString)]
            )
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
            try await ws.emit(
                updated,
                logger: logger,
                metadata: [
                    "connectionId": .string(connectionId.uuidString),
                    "conversationId": .string(snapshot.id.uuidString)
                ]
            )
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
            try await ws.emit(
                deleted,
                logger: logger,
                metadata: [
                    "connectionId": .string(connectionId.uuidString),
                    "conversationId": .string(snapshot.id.uuidString)
                ]
            )
            await eventEmitter.broadcastToAllConnections(deleted, excluding: connectionId)
            await MainActor.run { [weak self] in
                _ = self?.processedItemRequestIDs.removeValue(forKey: snapshot.id)
            }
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

    private func ensureConversationExists(for event: HistorySyncRequestEvent) async throws {
        let conversationId = event.conversation_id
        let existingSnapshot = try await storage.conversations.snapshot(conversationId)

        if let snapshot = event.conversation {
            if let existingSnapshot {
                let shouldUpsert = snapshot.lastActivityAt > existingSnapshot.lastActivityAt ||
                    snapshot.title != existingSnapshot.title ||
                    snapshot.state != existingSnapshot.state ||
                    snapshot.isDeleted != existingSnapshot.isDeleted
                if shouldUpsert {
                    try await storage.conversations.upsert(snapshot)
                }
            } else {
                try await storage.conversations.upsert(snapshot)
            }
            return
        }

        guard existingSnapshot == nil else { return }

        let createdAt = event.messages.map(\MessageSnapshot.createdAt).min() ?? Date()
        let lastActivity = event.messages.map(\MessageSnapshot.updatedAt).max() ?? createdAt

        try await storage.conversations.create(
            id: conversationId,
            title: nil,
            createdAt: createdAt,
            state: .idle
        )
        try await storage.conversations.markActivity(conversationId: conversationId, at: lastActivity)
    }

    private func upsertIncomingHistoryMessageIfNewer(_ message: MessageSnapshot) async throws -> Bool {
        if let existing = try await storage.messages.getSnapshot(message.id) {
            if existing.updatedAt >= message.updatedAt {
                return false
            }
        }
        try await storage.messages.upsert(message)
        return true
    }

    private func handleConversationSubscribe(_ event: ConversationSubscribeEvent, connectionId: UUID, ws _: WebSocket) async throws {
        _ = await clientHub.updateSubscription(connectionId: connectionId, conversationId: event.conversation_id)
        if let conversationId = event.conversation_id, let after = event.after_seq {
            let snapshots = try await storage.messages.messages(since: after, conversationId: conversationId)
            if snapshots.isEmpty == false {
                for snapshot in snapshots {
                    try await eventEmitter.sendMessageCreated(MessageDTO(snapshot: snapshot), conversationId: conversationId, initiating: connectionId)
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
            guard let state = await fetchConnectedLlmState(), let providerSnapshot = state.provider else {
                await eventEmitter.sendError(
                    msg: "LLM provider not ready",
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
                let requestID = UUID(uuidString: req.request_id) ?? UUID()
                _ = try await fetchModelList(for: providerSnapshot, requestID: requestID)
                let out = ProviderProbeResponseEvent(
                    request_id: req.request_id,
                    capability: req.capability,
                    ok: true
                )
                try await ws.emit(out, logger: logger)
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
            try await ws.emit(out, logger: logger)
        }
    }

    @MainActor
    private func handleTagsRequest(_ req: ProviderTagsRequestEvent, ws: WebSocket) async throws {
        do {
            let models: [String]
            if let state = await fetchConnectedLlmState(), let provider = state.provider {
                let requestID = UUID(uuidString: req.request_id) ?? UUID()
                models = try await fetchModelList(for: provider, requestID: requestID)
            } else {
                models = []
            }
            let out = ProviderTagsResponseEvent(
                request_id: req.request_id,
                data: models.map { TagInfo(id: $0) }
            )
            logger.info(
                "Resolved provider tags",
                metadata: [
                    "requestId": .string(req.request_id),
                    "modelCount": .stringConvertible(models.count)
                ]
            )
            try await ws.emit(
                out,
                logger: logger,
                metadata: [
                    "requestId": .string(req.request_id),
                    "modelCount": .stringConvertible(models.count)
                ]
            )
        } catch {
            await eventEmitter.sendError(
                msg: "Failed to load models",
                ws: ws,
                connectionId: nil,
                details: ["error": String(describing: error)]
            )
        }
    }

    @MainActor
    private func validateActiveLlmState(
        connectionId: UUID,
        eventType: RealtimeEventType,
        conversationId: UUID,
        requestId: UUID,
        responseId: UUID?,
        requireConnected: Bool = true
    ) async -> SessionState? {
        let result = await resolveActiveLlmState(requireConnected: requireConnected)
        switch result {
        case let .success(state):
            return state
        case let .failure(error):
            await emitSessionError(
                error,
                connectionId: connectionId,
                conversationId: conversationId,
                eventType: eventType,
                requestId: requestId,
                responseId: responseId
            )
            return nil
        }
    }

    @MainActor
    private func emitSessionError(
        _ error: ActiveLlmStateError,
        connectionId: UUID,
        conversationId: UUID,
        eventType: RealtimeEventType,
        requestId: UUID,
        responseId: UUID?
    ) async {
        var details: [String: String] = [
            "conversation_id": conversationId.uuidString,
            "type": eventType.rawValue,
            "request_id": requestId.uuidString
        ]
        if let responseId {
            details["response_id"] = responseId.uuidString
        }
        if case let .notReady(phase) = error {
            details["phase"] = phase.rawValue
        }
        if case let .serverBackedProvider(kind) = error {
            details["provider_kind"] = kind.rawValue
        }
        await eventEmitter.sendError(
            msg: error.errorDescription ?? "LLM session unavailable",
            ws: nil,
            connectionId: connectionId,
            details: details
        )
    }

    private func resolveActiveLlmState(requireConnected: Bool) async -> Result<SessionState, ActiveLlmStateError> {
        guard let state = await capabilitySessions.current(.llm) else {
            return .failure(.notSelected)
        }
        guard let provider = state.provider else {
            return .failure(.notSelected)
        }
        guard provider.conversationAuthority.isServerBacked == false else {
            return .failure(.serverBackedProvider(provider.providerKind))
        }

        if requireConnected {
            guard state.phase == .connected else {
                return .failure(.notReady(state.phase))
            }
            guard provider.requiresConnection == false || state.connectionId != nil else {
                return .failure(.connectionRequired)
            }
        } else {
            guard state.phase != .failed else {
                return .failure(.notReady(state.phase))
            }
        }
        return .success(state)
    }

    @MainActor
    private func handleSessionStateChange(_ state: SessionState) async {
        guard state.capability == .llm else { return }

        if let token = capabilityDisconnectToken {
            let shouldRemove =
                state.phase != .connected ||
                state.connectionId != token.connectionId
            if shouldRemove {
                capabilityDisconnectToken = nil
                Task { [capabilitySessions] in
                    await capabilitySessions.removeBeforeDisconnectHook(token)
                }
            } else {
                return
            }
        }

        guard state.phase == .connected, state.connectionId != nil else { return }

        let action: @Sendable () async -> Void = { [weak self] in
            guard let self else { return }
            guard let context = CapabilitySessionDisconnectContext.current else { return }
            await self.beforeDisconnectRegistry.notify(connectionId: context.token.connectionId)
        }

        if let token = await capabilitySessions.addBeforeDisconnectHook(.llm, action) {
            capabilityDisconnectToken = token
        }
    }

    private func fetchModelList(
        for provider: ProviderSnapshot,
        requestID: UUID
    ) async throws -> [String] {
        try await withCheckedThrowingContinuation { continuation in
            Task {
                do {
                    try await capabilitySessions.withLlmLease { lease in
                        guard let activeProvider = lease.state.provider else {
                            continuation.resume(throwing: RealtimeRoutesError.sessionUnavailable)
                            return
                        }
                        guard activeProvider.id == provider.id else {
                            continuation.resume(
                                throwing: RealtimeRoutesError.providerMismatch(
                                    expected: provider.id,
                                    actual: activeProvider.id
                                )
                            )
                            return
                        }
                        let models = try await lease.session.listModels(
                            LlmModelListRequest(requestID: requestID)
                        )
                        continuation.resume(returning: models)
                    }
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private func fetchConnectedLlmState() async -> SessionState? {
        guard let state = await capabilitySessions.current(.llm),
              state.phase == .connected else {
            return nil
        }
        return state
    }
}

private enum ActiveLlmStateError: LocalizedError {
    case notSelected
    case notReady(SessionPhase)
    case connectionRequired
    case serverBackedProvider(ProviderKind)

    var errorDescription: String? {
        switch self {
        case .notSelected:
            return "LLM provider not selected."
        case let .notReady(phase):
            return "LLM session not ready (phase: \(phase.rawValue))."
        case .connectionRequired:
            return "LLM session requires an active realtime connection."
        case let .serverBackedProvider(kind):
            return "Provider \(kind.rawValue) is server-backed and must use the remote pipeline."
        }
    }
}

private actor BeforeDisconnectRegistry {
    private var handlers: [UUID: @Sendable (UUID) async -> Void] = [:]

    func add(_ handler: @escaping @Sendable (UUID) async -> Void) -> UUID {
        let token = UUID()
        handlers[token] = handler
        return token
    }

    func remove(_ token: UUID) {
        handlers.removeValue(forKey: token)
    }

    func notify(connectionId: UUID) async {
        guard handlers.isEmpty == false else { return }
        for handler in handlers.values {
            await handler(connectionId)
        }
    }
}

private enum RealtimeRoutesError: LocalizedError {
    case sessionUnavailable
    case providerMismatch(expected: UUID, actual: UUID)

    var errorDescription: String? {
        switch self {
        case .sessionUnavailable:
            return "LLM session is not available."
        case let .providerMismatch(expected, actual):
            return "Active LLM provider changed (expected \(expected.uuidString), received \(actual.uuidString))."
        }
    }
}
