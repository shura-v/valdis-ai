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
        logger.debug("Registered connection \(ids.connectionId.uuidString, privacy: .public) for client \(ids.clientId.uuidString, privacy: .public)")
        return ids
    }

    func unregisterConnection(connectionId: UUID) async {
        await socketStore.remove(id: connectionId)
        _ = await clientHub.unregister(connectionId: connectionId)
        logger.debug("Unregistered connection \(connectionId.uuidString, privacy: .public)")
    }

    func handleInbound(text: String, ws: WebSocket, connectionId: UUID) async {
        do {
            let data = Data(text.utf8)
            let event = try RealtimeEventCodec.decode(data)
            logger.debug("Received event \(type(of: event).eventType.rawValue, privacy: .public) from connection \(connectionId.uuidString, privacy: .public)")
            try await handleInbound(event: event, ws: ws, connectionId: connectionId)
        } catch {
            logger.error("Failed to decode inbound event from connection \(connectionId.uuidString, privacy: .public): \(String(describing: error), privacy: .public)")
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
            logger.debug("No handler for event type \(type(of: event).eventType.rawValue, privacy: .public)")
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
            logger.debug("No legacy handler for event type \(type(of: event).eventType.rawValue, privacy: .public)")
            break
        }
    }

    private func handleMessagesSend(_ event: MessagesSendEvent, ws: WebSocket, connectionId: UUID) async throws {
        let now = Date()
        do {
            guard event.messages.isEmpty == false else { return }

            var conversationId = event.conversation_id
            var didCreateConversation = false

            if conversationId == nil {
                for payload in event.messages {
                    if let snapshot = try await deps.messages.getSnapshot(payload.id),
                       snapshot.conversationId != .null {
                        conversationId = snapshot.conversationId
                        break
                    }
                }
            }

            if let id = conversationId {
                try await deps.conversations.markActivity(conversationId: id, at: now)
            } else {
                let newConversationId = try await deps.conversations.create(createdAt: now, state: .idle)
                conversationId = newConversationId
                didCreateConversation = true
            }

            guard let conversationId else { return }

            var ignoredMessageIds: [UUID] = []
            var createdMessages: [Message] = []
            var offset: TimeInterval = 0

            for payload in event.messages {
                let trimmed = payload.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard trimmed.isEmpty == false else { continue }

                if try await deps.messages.getSnapshot(payload.id) != nil {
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
                try await deps.messages.insert(message)
                createdMessages.append(message)
                offset += 0.001
            }

            for ignoredId in ignoredMessageIds {
                await sendMessageIgnored(id: ignoredId, connectionId: connectionId)
            }

            let ackResponseId = createdMessages.first?.id.uuidString ?? event.messages.first?.id.uuidString

            if event.conversation_id == nil, let responseId = ackResponseId {
                let ack = MessageSendAckEvent(response_id: responseId, conversation_id: conversationId)
                logger.debug("Sending \(RealtimeEventType.messageSendAck.rawValue, privacy: .public) to connection \(connectionId.uuidString, privacy: .public) for conversation \(conversationId.uuidString, privacy: .public)")
                try await ws.send(RealtimeEventCodec.encodeString(ack))
            }

            if didCreateConversation {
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
                logger.debug("Sending \(RealtimeEventType.conversationCreated.rawValue, privacy: .public) to connection \(connectionId.uuidString, privacy: .public) for conversation \(conversationId.uuidString, privacy: .public)")
                try await ws.send(RealtimeEventCodec.encodeString(created))
                await broadcastToAllConnections(created, excluding: connectionId)
            }

            guard createdMessages.isEmpty == false else {
                if await inferenceStore.hasActiveInference(for: conversationId) {
                    return
                }
                return
            }

            let userDTOs = createdMessages.map { MessageDTO(snapshot: $0.toSnapshot()) }
            for dto in userDTOs {
                try await sendMessageCreated(dto, conversationId: conversationId, initiating: connectionId)
            }

            if await inferenceStore.hasActiveInference(for: conversationId) {
                await inferenceStore.cancel(conversationId: conversationId)
            }

            let inferenceId = UUID()
            await inferenceStore.setActive(conversationId: conversationId, inferenceId: inferenceId)
            await applyConversationState(conversationId, state: .streaming)
            await startInference(conversationId: conversationId, inferenceId: inferenceId)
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
            logger.debug("Sending \(RealtimeEventType.conversationHistoryResult.rawValue, privacy: .public) for request \(event.request_id.uuidString, privacy: .public) on conversation \(event.conversation_id.uuidString, privacy: .public)")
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
            logger.debug("Sending \(RealtimeEventType.conversationsListResult.rawValue, privacy: .public) for request \(event.request_id.uuidString, privacy: .public)")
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
            logger.debug("Sending \(RealtimeEventType.conversationUpdated.rawValue, privacy: .public) to connection \(connectionId.uuidString, privacy: .public) for conversation \(snapshot.id.uuidString, privacy: .public)")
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
            logger.debug("Sending \(RealtimeEventType.conversationDeleted.rawValue, privacy: .public) to connection \(connectionId.uuidString, privacy: .public) for conversation \(snapshot.id.uuidString, privacy: .public)")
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
            logger.debug("Sending \(RealtimeEventType.messageIgnored.rawValue, privacy: .public) to connection \(connectionId.uuidString, privacy: .public) for message \(id.uuidString, privacy: .public)")
            do {
                try await ws.send(payload)
            } catch {
                logger.error("Failed to send \(RealtimeEventType.messageIgnored.rawValue, privacy: .public) to connection \(connectionId.uuidString, privacy: .public): \(String(describing: error), privacy: .public)")
            }
        } else {
            logger.debug("No active socket for connection \(connectionId.uuidString, privacy: .public) when sending \(RealtimeEventType.messageIgnored.rawValue, privacy: .public)")
        }
    }

    private func sendMessageCreated(_ dto: MessageDTO, conversationId: UUID, initiating: UUID) async throws {
        let event = MessageCreatedEvent(conversation_id: conversationId, message: dto)
        let payload = try RealtimeEventCodec.encodeString(event)
        if let ws = await socketStore.socket(for: initiating) {
            logger.debug("Sending \(RealtimeEventType.messageCreated.rawValue, privacy: .public) to initiating connection \(initiating.uuidString, privacy: .public) for conversation \(conversationId.uuidString, privacy: .public) message \(dto.id.uuidString, privacy: .public)")
            do {
                try await ws.send(payload)
            } catch {
                logger.error("Failed to send \(RealtimeEventType.messageCreated.rawValue, privacy: .public) to connection \(initiating.uuidString, privacy: .public): \(String(describing: error), privacy: .public)")
                throw error
            }
        } else {
            logger.debug("No active socket for initiating connection \(initiating.uuidString, privacy: .public) when sending \(RealtimeEventType.messageCreated.rawValue, privacy: .public)")
        }
        await broadcastPayload(payload, conversationId: conversationId, excluding: initiating)
    }

    private func sendMessageUpdated(_ dto: MessageDTO, conversationId: UUID, initiating: UUID) async throws {
        let event = MessageUpdatedEvent(conversation_id: conversationId, message: dto)
        let payload = try RealtimeEventCodec.encodeString(event)
        if let ws = await socketStore.socket(for: initiating) {
            logger.debug("Sending \(RealtimeEventType.messageUpdated.rawValue, privacy: .public) to initiating connection \(initiating.uuidString, privacy: .public) for conversation \(conversationId.uuidString, privacy: .public) message \(dto.id.uuidString, privacy: .public)")
            do {
                try await ws.send(payload)
            } catch {
                logger.error("Failed to send \(RealtimeEventType.messageUpdated.rawValue, privacy: .public) to connection \(initiating.uuidString, privacy: .public): \(String(describing: error), privacy: .public)")
                throw error
            }
        } else {
            logger.debug("No active socket for initiating connection \(initiating.uuidString, privacy: .public) when sending \(RealtimeEventType.messageUpdated.rawValue, privacy: .public)")
        }
        await broadcastPayload(payload, conversationId: conversationId, excluding: initiating)
    }

    private func broadcast(event: RealtimeEvent, conversationId: UUID, excluding: UUID? = nil) async throws {
        let payload = try RealtimeEventCodec.encodeString(event)
        logger.debug("Broadcasting event \(type(of: event).eventType.rawValue, privacy: .public) for conversation \(conversationId.uuidString, privacy: .public) excluding \(excluding?.uuidString ?? "none", privacy: .public)")
        await broadcastPayload(payload, conversationId: conversationId, excluding: excluding)
    }

    private func broadcastPayload(_ payload: String, conversationId _: UUID, excluding: UUID? = nil) async {
        let sockets = await socketStore.allSockets()
        logger.debug("Broadcast payload to \(sockets.count, privacy: .public) connections excluding \(excluding?.uuidString ?? "none", privacy: .public)")
        for (connectionId, socket) in sockets {
            if let excluding, excluding == connectionId { continue }
            do {
                logger.debug("Sending broadcast payload to connection \(connectionId.uuidString, privacy: .public)")
                try await socket.send(payload)
            } catch {
                logger.error("Failed to send broadcast payload to connection \(connectionId.uuidString, privacy: .public): \(String(describing: error), privacy: .public)")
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
                logger.debug("Broadcasting \(RealtimeEventType.conversationUpdated.rawValue, privacy: .public) for conversation \(conversationId.uuidString, privacy: .public) due to state change")
                await broadcastToAllConnections(event)
            }
        } catch {
            logger.error("Failed to update conversation state for \(conversationId.uuidString, privacy: .public): \(String(describing: error), privacy: .public)")
        }
    }

    private func sendError(msg: String, ws: WebSocket?, details: [String: String]) async {
        let errorPayload = RealtimeErrorPayload(message: msg, details: details)
        let error = ErrorEvent(error: errorPayload)
        let encoded = (try? RealtimeEventCodec.encodeString(error)) ?? ""
        logger.debug("Sending \(RealtimeEventType.error.rawValue, privacy: .public) with message \(msg, privacy: .public) details \(String(describing: details), privacy: .public) to \(ws == nil ? \"all connections\" : \"single connection\", privacy: .public)")
        if let ws {
            do {
                try await ws.send(encoded)
            } catch {
                logger.error("Failed to send error event to connection: \(String(describing: error), privacy: .public)")
            }
        } else {
            let sockets = await socketStore.allSockets()
            logger.debug("Broadcasting error event to \(sockets.count, privacy: .public) connections")
            for (connectionId, socket) in sockets {
                do {
                    logger.debug("Sending error event to connection \(connectionId.uuidString, privacy: .public)")
                    try await socket.send(encoded)
                } catch {
                    logger.error("Failed to send error event to connection \(connectionId.uuidString, privacy: .public): \(String(describing: error), privacy: .public)")
                    await socketStore.remove(id: connectionId)
                }
            }
        }
    }

    private func broadcastToAllConnections(_ event: RealtimeEvent, excluding: UUID? = nil) async {
        guard let payload = try? RealtimeEventCodec.encodeString(event) else { return }
        let sockets = await socketStore.allSockets()
        logger.debug("Broadcasting event \(type(of: event).eventType.rawValue, privacy: .public) to \(sockets.count, privacy: .public) connections excluding \(excluding?.uuidString ?? "none", privacy: .public)")
        for (connectionId, socket) in sockets {
            if let excluding, excluding == connectionId { continue }
            do {
                logger.debug("Sending event \(type(of: event).eventType.rawValue, privacy: .public) to connection \(connectionId.uuidString, privacy: .public)")
                try await socket.send(payload)
            } catch {
                logger.error("Failed to send event \(type(of: event).eventType.rawValue, privacy: .public) to connection \(connectionId.uuidString, privacy: .public): \(String(describing: error), privacy: .public)")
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
            logger.debug("Sending \(RealtimeEventType.setupProviderProbeResult.rawValue, privacy: .public) for request \(req.request_id.uuidString, privacy: .public)")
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
            logger.debug("Sending \(RealtimeEventType.modelsListResult.rawValue, privacy: .public) for request \(req.request_id.uuidString, privacy: .public) with \(modelNames.count, privacy: .public) models")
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
