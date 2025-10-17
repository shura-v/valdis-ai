import Vapor
import Logging

final class RealtimeRoutes: @unchecked Sendable {
    private let deps: AppDependencies
    private let selection: SelectionContext
    private let graphRunner: GraphRunner
    private let clientHub = ClientHub()
    private let inferenceStore = InferenceContextStore()
    private let socketStore = SocketStore()
    private let logger = Logger(label: "RealtimeRoutes")


    init(
        deps: AppDependencies,
        selection: SelectionContext,
        graphRunner: GraphRunner
    ) {
        self.deps = deps
        self.selection = selection
        self.graphRunner = graphRunner

        Task {
            do {
                try await deps.conversations.resetStreamingStates()
            } catch {
                logger.error("Failed to reset streaming states: \(String(describing: error))")
            }
        }
    }

    func registerConnection(ws: WebSocket) async -> (connectionId: UUID, clientId: UUID) {
        let ids = await clientHub.register()
        await socketStore.set(ws, for: ids.connectionId)
        logger.debug("Registered connection \(ids.connectionId.uuidString) for client \(ids.clientId.uuidString)")
        return ids
    }

    func unregisterConnection(connectionId: UUID) async {
        await socketStore.remove(id: connectionId)
        _ = await clientHub.unregister(connectionId: connectionId)
        logger.debug("Unregistered connection \(connectionId.uuidString)")
    }

    func handleInbound(text: String, ws: WebSocket, connectionId: UUID) async {
        do {
            let data = Data(text.utf8)
            let event = try RealtimeEventCodec.decode(data)
            logger.debug("Received event \(type(of: event).eventType.rawValue) from connection \(connectionId.uuidString)")
            try await handleInbound(event: event, ws: ws, connectionId: connectionId)
        } catch {
            logger.error("Failed to decode inbound event from connection \(connectionId.uuidString): \(String(describing: error))")
            await sendError(
                msg: "Failed to decode event",
                ws: ws,
                details: ["error": String(describing: error)]
            )
        }
    }

    private func handleInbound(event: RealtimeEvent, ws: WebSocket, connectionId: UUID) async throws {
        switch type(of: event).eventType {
        case .conversationCreate:
            guard let ev = event as? ConversationCreateEvent else { return }
            try await handleConversationCreate(ev, ws: ws, connectionId: connectionId)
        case .providerResponseCreate:
            guard let ev = event as? ProviderResponseCreateEvent else { return }
            try await handleProviderResponseCreate(ev, ws: ws, connectionId: connectionId)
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
            logger.debug("No handler for event type \(type(of: event).eventType.rawValue)")
            break
        }
    }

    private func legacyHandle(event: RealtimeEvent, ws: WebSocket) async throws {
        switch type(of: event).eventType {
        case .providerProbeRequest:
            guard let req = event as? ProviderProbeRequestEvent else { return }
            try await handleProbe(req, ws: ws)
        case .providerModelListRequest:
            guard let req = event as? ProviderModelListRequestEvent else { return }
            try await handleModelsList(req, ws: ws)
        default:
            logger.debug("No legacy handler for event type \(type(of: event).eventType.rawValue)")
            break
        }
    }

    private func handleConversationCreate(
        _ event: ConversationCreateEvent,
        ws: WebSocket,
        connectionId: UUID
    ) async throws {
        let now = Date()
        logger.debug("[ConversationCreate] Handling creation request for \(event.conversation_id.uuidString)")
        do {
            if try await deps.conversations.snapshot(event.conversation_id) == nil {
                logger.debug("[ConversationCreate] Creating new conversation record")
                try await deps.conversations.create(
                    id: event.conversation_id,
                    createdAt: now,
                    state: .idle
                )
            } else {
                logger.debug("[ConversationCreate] Conversation already exists, skipping creation")
            }

            let snapshot = try await deps.conversations.snapshot(event.conversation_id)
                ?? ConversationSnapshot(
                    id: event.conversation_id,
                    title: nil,
                    createdAt: now,
                    lastActivityAt: now,
                    state: .idle
                )
            let created = ConversationCreatedEvent(
                conversation_id: event.conversation_id,
                conversation: ConversationDTO(snapshot: snapshot)
            )
            logger.debug("[ConversationCreate] Broadcasting conversation.created for \(event.conversation_id.uuidString)")
            try await ws.send(RealtimeEventCodec.encodeString(created))
            await broadcastToAllConnections(created, excluding: connectionId)
        } catch {
            await sendError(
                msg: "Failed to create conversation",
                ws: ws,
                details: [
                    "error": String(describing: error),
                    "conversation_id": event.conversation_id.uuidString,
                    "type": RealtimeEventType.conversationCreate.rawValue
                ]
            )
        }
    }

    private func handleProviderResponseCreate(_ event: ProviderResponseCreateEvent, ws: WebSocket, connectionId: UUID) async throws {
        let now = Date()
        logger.debug("[ProviderResponse] Starting handleProviderResponseCreate for connection \(connectionId.uuidString)")
        logger.debug("[ProviderResponse] Received \(event.messages.count) messages for conversation \(event.conversation_id.uuidString)")

        do {
            let conversationId = event.conversation_id
            guard let conversation = try await deps.conversations.snapshot(conversationId) else {
                logger.error("[ProviderResponse] Conversation \(conversationId.uuidString) not found")
                await sendError(
                    msg: "Conversation not found",
                    ws: ws,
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

            if event.messages.isEmpty,
               hadActiveInference,
               isErrorState == false {
                logger.debug("[ProviderResponse] Empty payload with active inference and non-error state, returning early")
                return
            }

            logger.debug("[ProviderResponse] Marking activity for conversation \(conversationId.uuidString)")
            try await deps.conversations.markActivity(conversationId: conversationId, at: now)

            var ignoredMessageIds: [UUID] = []
            var createdMessages: [MessageSnapshot] = []
            var offset: TimeInterval = 0

            logger.debug("[ProviderResponse] Processing \(event.messages.count) message payloads for conversation \(conversationId.uuidString)")

            let isRetryRequest = event.messages.isEmpty

            for (index, payload) in event.messages.enumerated() {
                logger.debug("[ProviderResponse] Processing message \(index + 1)/\(event.messages.count): \(payload.id.uuidString)")

                let trimmed = payload.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard trimmed.isEmpty == false else {
                    logger.debug("[ProviderResponse] Message \(payload.id.uuidString) is empty after trimming, skipping")
                    continue
                }

                if try await deps.messages.getSnapshot(payload.id) != nil {
                    logger.debug("[ProviderResponse] Message \(payload.id.uuidString) already exists, adding to ignored list")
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

                logger.debug("[ProviderResponse] Inserting new message \(payload.id.uuidString) with text length: \(trimmed.count)")
                try await deps.messages.insert(message)
                createdMessages.append(message)
                offset += 0.001
            }

            logger.debug("[ProviderResponse] Processed messages - Created: \(createdMessages.count), Ignored: \(ignoredMessageIds.count)")

            for ignoredId in ignoredMessageIds {
                logger.debug("[ProviderResponse] Sending ignored notification for message \(ignoredId.uuidString)")
                await sendConversationMessageIgnored(id: ignoredId, connectionId: connectionId)
            }

            if createdMessages.isEmpty {
                logger.debug("[ProviderResponse] No messages were created")
                if isRetryRequest == false {
                    if hadActiveInference {
                        logger.debug("[ProviderResponse] Active inference exists for conversation \(conversationId.uuidString), returning early")
                        return
                    }
                    logger.debug("[ProviderResponse] No active inference, returning early")
                    return
                }
            } else {
                logger.debug("[ProviderResponse] Broadcasting \(createdMessages.count) ConversationMessageCreated events")
                let userDTOs = createdMessages.map { MessageDTO(snapshot: $0) }
                for dto in userDTOs {
                    logger.debug("[ProviderResponse] Broadcasting ConversationMessageCreated for message \(dto.id.uuidString)")
                    try await sendConversationMessageCreated(dto, conversationId: conversationId, initiating: connectionId)
                }
            }

            if await inferenceStore.hasActiveInference(for: conversationId) {
                logger.debug("[ProviderResponse] Cancelling existing inference for conversation \(conversationId.uuidString)")
                await inferenceStore.cancel(conversationId: conversationId)
            }

            let inferenceId = UUID()
            logger.debug("[ProviderResponse] Starting new inference \(inferenceId.uuidString) for conversation \(conversationId.uuidString)")
            await inferenceStore.setActive(conversationId: conversationId, inferenceId: inferenceId)
            await applyConversationState(conversationId, state: .streaming)
            await startInference(
                conversationId: conversationId,
                inferenceId: inferenceId,
                model: event.model,
                params: event.params
            )

            logger.debug("[ProviderResponse] Successfully completed handleProviderResponseCreate for conversation \(conversationId.uuidString)")
        } catch {
            let details: [String: String] = [
                "error": String(describing: error),
                "conversation_id": event.conversation_id.uuidString,
                "type": RealtimeEventType.providerResponseCreate.rawValue
            ]
            await sendError(
                msg: "Failed to handle provider.response.create",
                ws: ws,
                details: details
            )
        }
    }

    private func handleHistoryRequest(_ event: ConversationHistoryRequestEvent, ws: WebSocket) async throws {
        do {
            let snapshots = try await deps.messages.messages(
                since: event.since_seq,
                conversationId: event.conversation_id
            )
            let dto = snapshots.map(MessageDTO.init)
            let result = ConversationHistoryResponseEvent(
                request_id: event.request_id,
                conversation_id: event.conversation_id,
                messages: dto
            )
            logger.debug("Sending \(RealtimeEventType.conversationHistoryResponse.rawValue) for request \(event.request_id.uuidString) on conversation \(event.conversation_id.uuidString)")
            try await ws.send(RealtimeEventCodec.encodeString(result))
        } catch {
            await sendError(
                msg: "Failed to load history",
                ws: ws,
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
            let snapshots = try await deps.conversations.listOrderedByActivity()
            let dto = snapshots.map(ConversationDTO.init)
            let result = ConversationListResponseEvent(
                request_id: event.request_id,
                conversations: dto
            )
            logger.debug("Sending \(RealtimeEventType.conversationListResponse.rawValue) for request \(event.request_id.uuidString)")
            try await ws.send(RealtimeEventCodec.encodeString(result))
        } catch {
            await sendError(
                msg: "Failed to list conversations",
                ws: ws,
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
            guard let snapshot = try await deps.conversations.rename(event.conversation_id, title: normalized) else {
                await sendError(
                    msg: "Conversation not found",
                    ws: ws,
                    details: ["conversation_id": event.conversation_id.uuidString]
                )
                return
            }
            let dto = ConversationDTO(snapshot: snapshot)
            let updated = ConversationUpdatedEvent(conversation_id: snapshot.id, conversation: dto)
            logger.debug("Sending \(RealtimeEventType.conversationUpdated.rawValue) to connection \(connectionId.uuidString) for conversation \(snapshot.id.uuidString)")
            try await ws.send(RealtimeEventCodec.encodeString(updated))
            await broadcastToAllConnections(updated, excluding: connectionId)
        } catch {
            await sendError(
                msg: "Failed to rename conversation",
                ws: ws,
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
            await inferenceStore.cancel(conversationId: conversationId)

            guard let snapshot = try await deps.conversations.delete(conversationId) else {
                await sendError(
                    msg: "Conversation not found",
                    ws: ws,
                    details: ["conversation_id": conversationId.uuidString]
                )
                return
            }
            try await deps.messages.deleteConversation(snapshot.id)
            let subscribers = await clientHub.subscribers(for: snapshot.id)
            if subscribers.isEmpty == false {
                for subscriber in subscribers {
                    _ = await clientHub.updateSubscription(connectionId: subscriber, conversationId: nil)
                }
            }
            let deleted = ConversationDeletedEvent(conversation_id: snapshot.id)
            logger.debug("Sending \(RealtimeEventType.conversationDeleted.rawValue) to connection \(connectionId.uuidString) for conversation \(snapshot.id.uuidString)")
            try await ws.send(RealtimeEventCodec.encodeString(deleted))
            await broadcastToAllConnections(deleted, excluding: connectionId)
        } catch {
            await sendError(
                msg: "Failed to delete conversation",
                ws: ws,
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
            let snapshots = try await deps.messages.messages(since: after, conversationId: conversationId)
            if snapshots.isEmpty == false {
                for snapshot in snapshots {
                    try await sendConversationMessageCreated(MessageDTO(snapshot: snapshot), conversationId: conversationId, initiating: connectionId)
                }
            }
        }
    }

    private func startInference(conversationId: UUID, inferenceId: UUID, model: String, params: LLMParams?) async {
        let task = Task { [weak self, model, params] in
            guard let self else { return }
            do {
                let text = try await self.runInference(
                    conversationId: conversationId,
                    inferenceId: inferenceId,
                    model: model,
                    params: params
                )
                let stillActive = await self.inferenceStore.matches(conversationId: conversationId, inferenceId: inferenceId)
                guard stillActive else { return }
                try await self.handleInferenceSuccess(
                    conversationId: conversationId,
                    inferenceId: inferenceId,
                    text: text
                )
            } catch {
                let stillActive = await self.inferenceStore.matches(conversationId: conversationId, inferenceId: inferenceId)
                guard stillActive else { return }
                await self.handleInferenceFailure(
                    conversationId: conversationId,
                    inferenceId: inferenceId,
                    error: error
                )
            }
        }
        await inferenceStore.attachTask(conversationId: conversationId, inferenceId: inferenceId, task: task)
    }

    private func runInference(
        conversationId: UUID,
        inferenceId: UUID,
        model: String,
        params: LLMParams?
    ) async throws -> String {
        try await withThrowingTaskGroup(of: String.self) { group in
            group.addTask { [graphRunner, model, params] in
                try await graphRunner.run(
                    runId: inferenceId.uuidString,
                    conversationId: conversationId,
                    model: model,
                    params: params
                )
            }

            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(120) * 1_000_000_000)
                throw InferenceTimeoutError()
            }

            guard let result = try await group.next() else {
                throw GraphRunnerError.cancelled
            }
            group.cancelAll()
            return result
        }
    }

    private func handleInferenceSuccess(conversationId: UUID, inferenceId: UUID, text: String) async throws {
        let now = Date()
        let assistantMessage = MessageSnapshot(
            id: UUID(),
            conversationId: conversationId,
            seq: 0,
            role: .assistant,
            text: text,
            createdAt: now,
            updatedAt: now
        )
        try await deps.messages.insert(assistantMessage)
        let dto = MessageDTO(snapshot: assistantMessage)
        try await broadcast(event: ConversationMessageCreatedEvent(conversation_id: conversationId, message: dto), conversationId: conversationId)
        try await deps.conversations.markActivity(conversationId: conversationId, at: now)
        await applyConversationState(conversationId, state: .idle)
        _ = await inferenceStore.clear(conversationId: conversationId, inferenceId: inferenceId)
    }

    private func handleInferenceFailure(conversationId: UUID, inferenceId: UUID, error: Error) async {
        let message = errorMessage(for: error)
        await applyConversationState(conversationId, state: .error(message))
        _ = await inferenceStore.clear(conversationId: conversationId, inferenceId: inferenceId)
    }

    private func errorMessage(for error: Error) -> String {
        if error is InferenceTimeoutError {
            return "\(AppEnvironment.shared.appName) response timed out."
        }
        if let graphError = error as? GraphRunnerError {
            return graphError.message
        }
        return "Assistant run failed"
    }

    private func sendConversationMessageIgnored(id: UUID, connectionId: UUID) async {
        guard let payload = try? RealtimeEventCodec.encodeString(ConversationMessageIgnoredEvent(message_id: id)) else { return }
        if let ws = await socketStore.socket(for: connectionId) {
            logger.debug("Sending \(RealtimeEventType.conversationMessageIgnored.rawValue) to connection \(connectionId.uuidString) for message \(id.uuidString)")
            do {
                try await ws.send(payload)
            } catch {
                logger.error("Failed to send \(RealtimeEventType.conversationMessageIgnored.rawValue) to connection \(connectionId.uuidString): \(String(describing: error))")
            }
        } else {
            logger.debug("No active socket for connection \(connectionId.uuidString) when sending \(RealtimeEventType.conversationMessageIgnored.rawValue)")
        }
    }

    private func sendConversationMessageCreated(_ dto: MessageDTO, conversationId: UUID, initiating: UUID) async throws {
        let event = ConversationMessageCreatedEvent(conversation_id: conversationId, message: dto)
        let payload = try RealtimeEventCodec.encodeString(event)
        if let ws = await socketStore.socket(for: initiating) {
            logger.debug("Sending \(RealtimeEventType.conversationMessageCreated.rawValue) to initiating connection \(initiating.uuidString) for conversation \(conversationId.uuidString) message \(dto.id.uuidString)")
            do {
                try await ws.send(payload)
            } catch {
                logger.error("Failed to send \(RealtimeEventType.conversationMessageCreated.rawValue) to connection \(initiating.uuidString): \(String(describing: error))")
                throw error
            }
        } else {
            logger.debug("No active socket for initiating connection \(initiating.uuidString) when sending \(RealtimeEventType.conversationMessageCreated.rawValue)")
        }
        await broadcastPayload(payload, conversationId: conversationId, excluding: initiating)
    }

    private func sendConversationMessageUpdated(_ dto: MessageDTO, conversationId: UUID, initiating: UUID) async throws {
        let event = ConversationMessageUpdatedEvent(conversation_id: conversationId, message: dto)
        let payload = try RealtimeEventCodec.encodeString(event)
        if let ws = await socketStore.socket(for: initiating) {
            logger.debug("Sending \(RealtimeEventType.conversationMessageUpdated.rawValue) to initiating connection \(initiating.uuidString) for conversation \(conversationId.uuidString) message \(dto.id.uuidString)")
            do {
                try await ws.send(payload)
            } catch {
                logger.error("Failed to send \(RealtimeEventType.conversationMessageUpdated.rawValue) to connection \(initiating.uuidString): \(String(describing: error))")
                throw error
            }
        } else {
            logger.debug("No active socket for initiating connection \(initiating.uuidString) when sending \(RealtimeEventType.conversationMessageUpdated.rawValue)")
        }
        await broadcastPayload(payload, conversationId: conversationId, excluding: initiating)
    }

    private func broadcast(event: RealtimeEvent, conversationId: UUID, excluding: UUID? = nil) async throws {
        let payload = try RealtimeEventCodec.encodeString(event)
        logger.debug("Broadcasting event \(type(of: event).eventType.rawValue) for conversation \(conversationId.uuidString) excluding \(excluding?.uuidString ?? "none")")
        await broadcastPayload(payload, conversationId: conversationId, excluding: excluding)
    }

    private func broadcastPayload(_ payload: String, conversationId _: UUID, excluding: UUID? = nil) async {
        let sockets = await socketStore.allSockets()
        logger.debug("Broadcast payload to \(sockets.count) connections excluding \(excluding?.uuidString ?? "none")")
        for (connectionId, socket) in sockets {
            if let excluding, excluding == connectionId { continue }
            do {
                logger.debug("Sending broadcast payload to connection \(connectionId.uuidString)")
                try await socket.send(payload)
            } catch {
                logger.error("Failed to send broadcast payload to connection \(connectionId.uuidString): \(String(describing: error))")
                await socketStore.remove(id: connectionId)
            }
        }
    }

    private func applyConversationState(_ conversationId: UUID, state: ConversationState) async {
        do {
            try await deps.conversations.updateState(conversationId: conversationId, state: state)
            if let snapshot = try await deps.conversations.snapshot(conversationId) {
                let dto = ConversationDTO(snapshot: snapshot)
                let event = ConversationUpdatedEvent(conversation_id: conversationId, conversation: dto)
                logger.debug("Broadcasting \(RealtimeEventType.conversationUpdated.rawValue) for conversation \(conversationId.uuidString) due to state change")
                await broadcastToAllConnections(event)
            }
        } catch {
            logger.error("Failed to update conversation state for \(conversationId.uuidString): \(String(describing: error))")
        }
    }

    private func sendError(msg: String, ws: WebSocket?, details: [String: String]) async {
        let errorPayload = RealtimeErrorPayload(message: msg, details: details)
        let error = ErrorEvent(error: errorPayload)
        let encoded = (try? RealtimeEventCodec.encodeString(error)) ?? ""
        logger.debug("Sending \(RealtimeEventType.error.rawValue) with message \(msg) details \(String(describing: details)) to \(ws == nil ? "all connections" : "single connection")")
        if let ws {
            do {
                try await ws.send(encoded)
            } catch {
                logger.error("Failed to send error event to connection: \(String(describing: error))")
            }
        } else {
            let sockets = await socketStore.allSockets()
            logger.debug("Broadcasting error event to \(sockets.count) connections")
            for (connectionId, socket) in sockets {
                do {
                    logger.debug("Sending error event to connection \(connectionId.uuidString)")
                    try await socket.send(encoded)
                } catch {
                    logger.error("Failed to send error event to connection \(connectionId.uuidString): \(String(describing: error))")
                    await socketStore.remove(id: connectionId)
                }
            }
        }
    }

    private func broadcastToAllConnections(_ event: RealtimeEvent, excluding: UUID? = nil) async {
        guard let payload = try? RealtimeEventCodec.encodeString(event) else { return }
        let sockets = await socketStore.allSockets()
        logger.debug("Broadcasting event \(type(of: event).eventType.rawValue) to \(sockets.count) connections excluding \(excluding?.uuidString ?? "none")")
        for (connectionId, socket) in sockets {
            if let excluding, excluding == connectionId { continue }
            do {
                logger.debug("Sending event \(type(of: event).eventType.rawValue) to connection \(connectionId.uuidString)")
                try await socket.send(payload)
            } catch {
                logger.error("Failed to send event \(type(of: event).eventType.rawValue) to connection \(connectionId.uuidString): \(String(describing: error))")
                await socketStore.remove(id: connectionId)
            }
        }
    }

    private func handleProbe(_ req: ProviderProbeRequestEvent, ws: WebSocket) async throws {
        let llmFacade: LLMFacadeType?

        switch req.provider_kind {
        case "ollama":
            llmFacade = deps.makeLLMFacade(
                kind: .ollama,
                baseURL: req.baseURL,
                keychainRef: req.keychain_ref,
                credentials: req.bearer
            )
        default:
            await sendError(msg: "Unsupported provider", ws: ws, details: ["provider_kind": req.provider_kind])
            return
        }

        do {
            try await llmFacade?.probeConnection()
            let out = ProviderProbeResponseEvent(
                request_id: req.request_id,
                provider_kind: req.provider_kind,
                ok: true
            )
            logger.debug("Sending \(RealtimeEventType.providerProbeResponse.rawValue) for request \(req.request_id)")
            try await ws.send(RealtimeEventCodec.encodeString(out))
        } catch {
            await sendError(
                msg: "Probe failed",
                ws: ws,
                details: [
                    "provider_kind": req.provider_kind,
                    "error": String(describing: error)
                ]
            )
        }
    }

    private func handleModelsList(_ req: ProviderModelListRequestEvent, ws: WebSocket) async throws {
        do {
            let active = await MainActor.run { [deps = deps, selection = selection] in
                deps.acquireCurrentLLM(from: selection)
            }
            var modelNames: [String] = []
            if let (llm, _) = active {
                modelNames = try await llm.listModels()
            }
            let out = ProviderModelListResponseEvent(
                request_id: req.request_id,
                data: modelNames.map { ModelInfo(id: $0) }
            )
            logger.debug("Sending \(RealtimeEventType.providerModelListResponse.rawValue) for request \(req.request_id) with \(modelNames.count) models")
            try await ws.send(RealtimeEventCodec.encodeString(out))
        } catch {
            await sendError(
                msg: "Failed to load models",
                ws: ws,
                details: ["error": String(describing: error)]
            )
        }
    }
}

private struct InferenceTimeoutError: Error {}

private actor SocketStore {
    private var sockets: [UUID: WebSocket] = [:]

    func set(_ socket: WebSocket, for id: UUID) {
        sockets[id] = socket
    }

    func remove(id: UUID) {
        sockets.removeValue(forKey: id)
    }

    func socket(for id: UUID) -> WebSocket? {
        sockets[id]
    }

    func allSockets() -> [UUID: WebSocket] {
        sockets
    }
}
