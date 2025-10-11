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
                print("[Realtime] Failed to reset streaming states: \(error)")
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
        case .messagesSend:
            guard let ev = event as? MessagesSendEvent else { return }
            try await handleMessagesSend(ev, ws: ws, connectionId: connectionId)
        case .conversationHistoryRequest:
            guard let ev = event as? ConversationHistoryRequestEvent else { return }
            try await handleHistoryRequest(ev, ws: ws)
        case .sessionUpdate:
            guard let ev = event as? SessionUpdateEvent else { return }
            try await handleSessionUpdate(ev, connectionId: connectionId, ws: ws)
        case .conversationsListRequest:
            guard let ev = event as? ConversationsListRequestEvent else { return }
            try await handleConversationsListRequest(ev, ws: ws)
        case .conversationRenameRequest:
            guard let ev = event as? ConversationRenameRequestEvent else { return }
            try await handleConversationRename(ev, ws: ws, connectionId: connectionId)
        case .conversationDeleteRequest:
            guard let ev = event as? ConversationDeleteRequestEvent else { return }
            try await handleConversationDelete(ev, ws: ws, connectionId: connectionId)
        case .setupProviderProbeRequest, .modelsListRequest:
            try await legacyHandle(event: event, ws: ws)
        default:
            logger.debug("No handler for event type \(type(of: event).eventType.rawValue)")
            break
        }
    }

    private func legacyHandle(event: RealtimeEvent, ws: WebSocket) async throws {
        switch type(of: event).eventType {
        case .setupProviderProbeRequest:
            guard let req = event as? SetupProviderProbeRequestEvent else { return }
            try await handleProbe(req, ws: ws)
        case .modelsListRequest:
            guard let req = event as? ModelsListRequestEvent else { return }
            try await handleModelsList(req, ws: ws)
        default:
            logger.debug("No legacy handler for event type \(type(of: event).eventType.rawValue)")
            break
        }
    }

    private func handleMessagesSend(_ event: MessagesSendEvent, ws: WebSocket, connectionId: UUID) async throws {
        let now = Date()
        logger.debug("[MessagesSend] Starting handleMessagesSend for connection \(connectionId.uuidString)")
        logger.debug("[MessagesSend] Received \(event.messages.count) messages, existing conversation_id: \(event.conversation_id?.uuidString ?? "nil")")
        
        do {
            guard event.messages.isEmpty == false else { 
                logger.debug("[MessagesSend] No messages in event, returning early")
                return 
            }

            var conversationId = event.conversation_id
            var didCreateConversation = false
            
            logger.debug("[MessagesSend] Initial conversationId: \(conversationId?.uuidString ?? "nil")")

            // Try to find existing conversation from message snapshots
            if conversationId == nil {
                logger.debug("[MessagesSend] No conversationId provided, searching in existing message snapshots")
                for payload in event.messages {
                    logger.debug("[MessagesSend] Checking message \(payload.id.uuidString) for existing snapshot")
                    if let snapshot = try await deps.messages.getSnapshot(payload.id),
                       snapshot.conversationId != .null {
                        conversationId = snapshot.conversationId
                        logger.debug("[MessagesSend] Found existing conversationId from message snapshot: \(conversationId!.uuidString)")
                        break
                    }
                }
            }

            // Mark activity or create new conversation
            if let id = conversationId {
                logger.debug("[MessagesSend] Marking activity for existing conversation \(id.uuidString)")
                try await deps.conversations.markActivity(conversationId: id, at: now)
            } else {
                logger.debug("[MessagesSend] Creating new conversation")
                let newConversationId = try await deps.conversations.create(createdAt: now, state: .idle)
                conversationId = newConversationId
                didCreateConversation = true
                logger.debug("[MessagesSend] Created new conversation \(newConversationId.uuidString)")
            }

            guard let conversationId else { 
                logger.error("[MessagesSend] Failed to get conversationId, returning early")
                return 
            }

            var ignoredMessageIds: [UUID] = []
            var createdMessages: [Message] = []
            var offset: TimeInterval = 0

            logger.debug("[MessagesSend] Processing \(event.messages.count) message payloads for conversation \(conversationId.uuidString)")

            // Process each message payload
            for (index, payload) in event.messages.enumerated() {
                logger.debug("[MessagesSend] Processing message \(index + 1)/\(event.messages.count): \(payload.id.uuidString)")
                
                let trimmed = payload.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard trimmed.isEmpty == false else { 
                    logger.debug("[MessagesSend] Message \(payload.id.uuidString) is empty after trimming, skipping")
                    continue 
                }

                // Check if message already exists
                if try await deps.messages.getSnapshot(payload.id) != nil {
                    logger.debug("[MessagesSend] Message \(payload.id.uuidString) already exists, adding to ignored list")
                    ignoredMessageIds.append(payload.id)
                    continue
                }

                let createdAt = now.addingTimeInterval(offset)
                let message = Message(
                    id: payload.id,
                    conversationId: conversationId,
                    role: .user,
                    text: trimmed,
                    createdAt: createdAt,
                    updatedAt: createdAt
                )
                
                logger.debug("[MessagesSend] Inserting new message \(payload.id.uuidString) with text length: \(trimmed.count)")
                try await deps.messages.insert(message)
                createdMessages.append(message)
                offset += 0.001
            }

            logger.debug("[MessagesSend] Processed messages - Created: \(createdMessages.count), Ignored: \(ignoredMessageIds.count)")

            // Send ignored message notifications
            for ignoredId in ignoredMessageIds {
                logger.debug("[MessagesSend] Sending ignored notification for message \(ignoredId.uuidString)")
                await sendMessageIgnored(id: ignoredId, connectionId: connectionId)
            }

            let ackResponseId = createdMessages.first?.id.uuidString ?? event.messages.first?.id.uuidString

            // Send ACK for new conversations
            if event.conversation_id == nil, let responseId = ackResponseId {
                logger.debug("[MessagesSend] Sending MessageSendAck for new conversation \(conversationId.uuidString) with response_id \(responseId)")
                let ack = MessageSendAckEvent(response_id: responseId, conversation_id: conversationId)
                try await ws.send(RealtimeEventCodec.encodeString(ack))
            }

            // Send conversation created event
            if didCreateConversation {
                logger.debug("[MessagesSend] Broadcasting ConversationCreated event for \(conversationId.uuidString)")
                let snapshot = try await deps.conversations.snapshot(conversationId)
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
                try await ws.send(RealtimeEventCodec.encodeString(created))
                await broadcastToAllConnections(created, excluding: connectionId)
            }

            guard createdMessages.isEmpty == false else {
                logger.debug("[MessagesSend] No messages were created")
                if await inferenceStore.hasActiveInference(for: conversationId) {
                    logger.debug("[MessagesSend] Active inference exists for conversation \(conversationId.uuidString), returning early")
                    return
                }
                logger.debug("[MessagesSend] No active inference, returning early")
                return
            }

            // Send message created events
            logger.debug("[MessagesSend] Broadcasting \(createdMessages.count) MessageCreated events")
            let userDTOs = createdMessages.map { MessageDTO(snapshot: $0.toSnapshot()) }
            for dto in userDTOs {
                logger.debug("[MessagesSend] Broadcasting MessageCreated for message \(dto.id.uuidString)")
                try await sendMessageCreated(dto, conversationId: conversationId, initiating: connectionId)
            }

            // Cancel existing inference if any
            if await inferenceStore.hasActiveInference(for: conversationId) {
                logger.debug("[MessagesSend] Cancelling existing inference for conversation \(conversationId.uuidString)")
                await inferenceStore.cancel(conversationId: conversationId)
            }

            // Start new inference
            let inferenceId = UUID()
            logger.debug("[MessagesSend] Starting new inference \(inferenceId.uuidString) for conversation \(conversationId.uuidString)")
            await inferenceStore.setActive(conversationId: conversationId, inferenceId: inferenceId)
            await applyConversationState(conversationId, state: .streaming)
            await startInference(conversationId: conversationId, inferenceId: inferenceId)
            
            logger.debug("[MessagesSend] Successfully completed handleMessagesSend for conversation \(conversationId.uuidString)")
        } catch {
            var details: [String: String] = [
                "error": String(describing: error),
                "type": RealtimeEventType.messagesSend.rawValue
            ]
            if let responseId = event.messages.first?.id.uuidString {
                details["response_id"] = responseId
            }
            await sendError(
                msg: "Failed to handle messages.send",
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
            let result = ConversationHistoryResultEvent(
                request_id: event.request_id,
                conversation_id: event.conversation_id,
                messages: dto
            )
//            logger.debug("Sending \(RealtimeEventType.conversationHistoryResult.rawValue) for request \(event.request_id.uuidString) on conversation \(event.conversation_id.uuidString)")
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

    private func handleConversationsListRequest(_ event: ConversationsListRequestEvent, ws: WebSocket) async throws {
        do {
            let snapshots = try await deps.conversations.listOrderedByActivity()
            let dto = snapshots.map(ConversationDTO.init)
            let result = ConversationsListResultEvent(
                request_id: event.request_id,
                conversations: dto
            )
//            logger.debug("Sending \(RealtimeEventType.conversationsListResult.rawValue) for request \(event.request_id.uuidString)")
            try await ws.send(RealtimeEventCodec.encodeString(result))
        } catch {
            await sendError(
                msg: "Failed to list conversations",
                ws: ws,
                details: [
                    "error": String(describing: error),
                    "request_id": event.request_id.uuidString,
                    "type": RealtimeEventType.conversationsListRequest.rawValue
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
//            logger.debug("Sending \(RealtimeEventType.conversationUpdated.rawValue) to connection \(connectionId.uuidString) for conversation \(snapshot.id.uuidString)")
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
            guard let snapshot = try await deps.conversations.delete(event.conversation_id) else {
                await sendError(
                    msg: "Conversation not found",
                    ws: ws,
                    details: ["conversation_id": event.conversation_id.uuidString]
                )
                return
            }
            await inferenceStore.cancel(conversationId: snapshot.id)
            try await deps.messages.deleteConversation(snapshot.id)
            let subscribers = await clientHub.subscribers(for: snapshot.id)
            if subscribers.isEmpty == false {
                for subscriber in subscribers {
                    _ = await clientHub.updateSubscription(connectionId: subscriber, conversationId: nil)
                }
            }
            let deleted = ConversationDeletedEvent(conversation_id: snapshot.id)
//            logger.debug("Sending \(RealtimeEventType.conversationDeleted.rawValue) to connection \(connectionId.uuidString) for conversation \(snapshot.id.uuidString)")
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

    private func handleSessionUpdate(_ event: SessionUpdateEvent, connectionId: UUID, ws _: WebSocket) async throws {
        _ = await clientHub.updateSubscription(connectionId: connectionId, conversationId: event.conversation_id)
        if let conversationId = event.conversation_id, let after = event.after_seq {
            let snapshots = try await deps.messages.messages(since: after, conversationId: conversationId)
            if snapshots.isEmpty == false {
                for snapshot in snapshots {
                    try await sendMessageCreated(MessageDTO(snapshot: snapshot), conversationId: conversationId, initiating: connectionId)
                }
            }
        }
    }

    private func startInference(conversationId: UUID, inferenceId: UUID) async {
        let task = Task { [weak self] in
            guard let self else { return }
            do {
                let text = try await self.runInference(conversationId: conversationId, inferenceId: inferenceId)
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

    private func runInference(conversationId: UUID, inferenceId: UUID) async throws -> String {
        try await withThrowingTaskGroup(of: String.self) { group in
            group.addTask { [graphRunner] in
                try await graphRunner.run(runId: inferenceId.uuidString, conversationId: conversationId)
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
        let assistantMessage = Message(
            id: UUID(),
            conversationId: conversationId,
            role: .assistant,
            text: text,
            createdAt: now,
            updatedAt: now
        )
        try await deps.messages.insert(assistantMessage)
        let dto = MessageDTO(snapshot: assistantMessage.toSnapshot())
        try await broadcast(event: MessageCreatedEvent(conversation_id: conversationId, message: dto), conversationId: conversationId)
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
            return "Valdis response timed out."
        }
        if let graphError = error as? GraphRunnerError {
            return graphError.message
        }
        return "Assistant run failed"
    }

    private func sendMessageIgnored(id: UUID, connectionId: UUID) async {
        guard let payload = try? RealtimeEventCodec.encodeString(MessageIgnoredEvent(message_id: id)) else { return }
        if let ws = await socketStore.socket(for: connectionId) {
//            logger.debug("Sending \(RealtimeEventType.messageIgnored.rawValue) to connection \(connectionId.uuidString) for message \(id.uuidString)")
            do {
                try await ws.send(payload)
            } catch {
//                logger.error("Failed to send \(RealtimeEventType.messageIgnored.rawValue) to connection \(connectionId.uuidString): \(String(describing: error))")
            }
        } else {
//            logger.debug("No active socket for connection \(connectionId.uuidString) when sending \(RealtimeEventType.messageIgnored.rawValue)")
        }
    }

    private func sendMessageCreated(_ dto: MessageDTO, conversationId: UUID, initiating: UUID) async throws {
        let event = MessageCreatedEvent(conversation_id: conversationId, message: dto)
        let payload = try RealtimeEventCodec.encodeString(event)
        if let ws = await socketStore.socket(for: initiating) {
//            logger.debug("Sending \(RealtimeEventType.messageCreated.rawValue) to initiating connection \(initiating.uuidString) for conversation \(conversationId.uuidString) message \(dto.id.uuidString)")
            do {
                try await ws.send(payload)
            } catch {
//                logger.error("Failed to send \(RealtimeEventType.messageCreated.rawValue) to connection \(initiating.uuidString): \(String(describing: error))")
                throw error
            }
        } else {
//            logger.debug("No active socket for initiating connection \(initiating.uuidString) when sending \(RealtimeEventType.messageCreated.rawValue)")
        }
        await broadcastPayload(payload, conversationId: conversationId, excluding: initiating)
    }

    private func sendMessageUpdated(_ dto: MessageDTO, conversationId: UUID, initiating: UUID) async throws {
        let event = MessageUpdatedEvent(conversation_id: conversationId, message: dto)
        let payload = try RealtimeEventCodec.encodeString(event)
        if let ws = await socketStore.socket(for: initiating) {
            logger.debug("Sending \(RealtimeEventType.messageUpdated.rawValue) to initiating connection \(initiating.uuidString) for conversation \(conversationId.uuidString) message \(dto.id.uuidString)")
            do {
                try await ws.send(payload)
            } catch {
                logger.error("Failed to send \(RealtimeEventType.messageUpdated.rawValue) to connection \(initiating.uuidString): \(String(describing: error))")
                throw error
            }
        } else {
            logger.debug("No active socket for initiating connection \(initiating.uuidString) when sending \(RealtimeEventType.messageUpdated.rawValue)")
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

    private func handleProbe(_ req: SetupProviderProbeRequestEvent, ws: WebSocket) async throws {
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
            let out = SetupProviderProbeResultEvent(
                request_id: req.request_id,
                provider_kind: req.provider_kind,
                ok: true
            )
            logger.debug("Sending \(RealtimeEventType.setupProviderProbeResult.rawValue) for request \(req.request_id)")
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

    private func handleModelsList(_ req: ModelsListRequestEvent, ws: WebSocket) async throws {
        do {
            let active = await MainActor.run { [deps = deps, selection = selection] in
                deps.acquireCurrentLLM(from: selection)
            }
            var modelNames: [String] = []
            if let (llm, _) = active {
                modelNames = try await llm.listModels()
            }
            let out = ModelsListResultEvent(
                request_id: req.request_id,
                data: modelNames.map { ModelInfo(id: $0) }
            )
            logger.debug("Sending \(RealtimeEventType.modelsListResult.rawValue) for request \(req.request_id) with \(modelNames.count) models")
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
