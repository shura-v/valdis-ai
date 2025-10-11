import Vapor

final class RealtimeRoutes: @unchecked Sendable {
    private let deps: AppDependencies
    private let selection: SelectionContext
    private let graphRunner: GraphRunner
    private let clientHub = ClientHub()
    private let responseStore = ResponseContextStore()
    private let socketStore = SocketStore()

    init(
        deps: AppDependencies,
        selection: SelectionContext,
        graphRunner: GraphRunner
    ) {
        self.deps = deps
        self.selection = selection
        self.graphRunner = graphRunner
    }

    func registerConnection(ws: WebSocket) async -> (connectionId: UUID, clientId: UUID) {
        let ids = await clientHub.register()
        await socketStore.set(ws, for: ids.connectionId)
        return ids
    }

    func unregisterConnection(connectionId: UUID) async {
        await socketStore.remove(id: connectionId)
        _ = await clientHub.unregister(connectionId: connectionId)
    }

    func handleInbound(text: String, ws: WebSocket, connectionId: UUID) async {
        do {
            let data = Data(text.utf8)
            let event = try RealtimeEventCodec.decode(data)
            try await handleInbound(event: event, ws: ws, connectionId: connectionId)
        } catch {
            await sendError(
                msg: "Failed to decode event",
                ws: ws,
                details: ["error": String(describing: error)]
            )
        }
    }

    private func handleInbound(event: RealtimeEvent, ws: WebSocket, connectionId: UUID) async throws {
        switch type(of: event).eventType {
        case .messageSend:
            guard let ev = event as? MessageSendEvent else { return }
            try await handleMessageSend(ev, ws: ws, connectionId: connectionId)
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
        case .responseCancel:
            guard let ev = event as? ResponseCancelEvent else { return }
            try await handleResponseCancel(ev, connectionId: connectionId)
        case .setupProviderProbeRequest, .modelsListRequest:
            try await legacyHandle(event: event, ws: ws)
        default:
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
            break
        }
    }

    private func handleMessageSend(_ event: MessageSendEvent, ws: WebSocket, connectionId: UUID) async throws {
        let now = Date()
        do {
            if let conversationId = event.conversation_id {
                try await deps.conversations.markActivity(conversationId: conversationId, at: now)
                let existingUser = try await deps.messages.getSnapshot(event.message_id)
                let existingAssistant = try await deps.messages.getSnapshot(event.assistant_message_id)
                let userCreatedAt = existingUser?.createdAt ?? now
                let assistantCreatedAt = existingAssistant?.createdAt ?? now.addingTimeInterval(0.001)
                let userMessage = Message(
                    id: event.message_id,
                    conversationId: conversationId,
                    role: .user,
                    text: event.text,
                    createdAt: userCreatedAt,
                    updatedAt: now,
                    error: nil
                )
                let assistantMessage = Message(
                    id: event.assistant_message_id,
                    conversationId: conversationId,
                    role: .assistant,
                    text: "",
                    createdAt: assistantCreatedAt,
                    updatedAt: now,
                    error: nil
                )
                try await deps.messages.upsert(userMessage)
                try await deps.messages.upsert(assistantMessage)
                await responseStore.store(
                    responseId: event.response_id,
                    conversationId: conversationId,
                    userMessageId: userMessage.id,
                    assistantMessageId: assistantMessage.id
                )
                await applyConversationState(conversationId, state: .streaming)
                let userDTO = MessageDTO(snapshot: userMessage.toSnapshot())
                let assistantDTO = MessageDTO(snapshot: assistantMessage.toSnapshot())
                if existingUser == nil {
                    try await sendMessageCreated(userDTO, conversationId: conversationId, initiating: connectionId)
                } else {
                    try await sendMessageUpdated(userDTO, conversationId: conversationId, initiating: connectionId)
                }
                if existingAssistant == nil {
                    try await sendMessageCreated(assistantDTO, conversationId: conversationId, initiating: connectionId)
                } else {
                    try await sendMessageUpdated(assistantDTO, conversationId: conversationId, initiating: connectionId)
                }
                let subscribers = await clientHub.subscriberCount(for: conversationId)
                if subscribers > 0 {
                    try await startInference(
                        conversationId: conversationId,
                        user: userDTO,
                        assistant: assistantDTO
                    )
                }
            } else {
                let conversationId = try await deps.conversations.create(createdAt: now, state: .streaming)
                let userMessage = Message(
                    id: event.message_id,
                    conversationId: conversationId,
                    role: .user,
                    text: event.text,
                    createdAt: now,
                    updatedAt: now,
                    error: nil
                )
                let assistantMessage = Message(
                    id: event.assistant_message_id,
                    conversationId: conversationId,
                    role: .assistant,
                    text: "",
                    createdAt: now.addingTimeInterval(0.001),
                    updatedAt: now,
                    error: nil
                )
                try await deps.messages.insert(userMessage)
                try await deps.messages.insert(assistantMessage)
                await responseStore.store(
                    responseId: event.response_id,
                    conversationId: conversationId,
                    userMessageId: userMessage.id,
                    assistantMessageId: assistantMessage.id
                )
                let snapshot = try await deps.conversations.snapshot(conversationId)
                    ?? ConversationSnapshot(
                        id: conversationId,
                        title: nil,
                        createdAt: now,
                        lastActivityAt: now,
                        state: .streaming
                    )
                let created = ConversationCreatedEvent(
                    conversation_id: conversationId,
                    conversation: ConversationDTO(snapshot: snapshot)
                )
                try await ws.send(RealtimeEventCodec.encodeString(created))
                await broadcastToAllConnections(created, excluding: connectionId)
                let userDTO = MessageDTO(snapshot: userMessage.toSnapshot())
                let assistantDTO = MessageDTO(snapshot: assistantMessage.toSnapshot())
                try await sendMessageCreated(userDTO, conversationId: conversationId, initiating: connectionId)
                try await sendMessageCreated(assistantDTO, conversationId: conversationId, initiating: connectionId)
            }
        } catch {
            await sendError(
                msg: "Failed to handle message.send",
                ws: ws,
                details: ["error": String(describing: error)]
            )
        }
    }

    private func handleHistoryRequest(_ event: ConversationHistoryRequestEvent, ws: WebSocket) async throws {
        do {
            let snapshots = try await deps.messages.messages(
                after: event.from_message_id,
                conversationId: event.conversation_id
            )
            let dto = snapshots.map(MessageDTO.init)
            let result = ConversationHistoryResultEvent(
                request_id: event.request_id,
                conversation_id: event.conversation_id,
                messages: dto
            )
            try await ws.send(RealtimeEventCodec.encodeString(result))
        } catch {
            await sendError(
                msg: "Failed to load history",
                ws: ws,
                details: [
                    "conversation_id": event.conversation_id.uuidString,
                    "from_message_id": event.from_message_id?.uuidString ?? "nil",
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
            try await deps.messages.deleteConversation(snapshot.id)
            let subscribers = await clientHub.subscribers(for: snapshot.id)
            if subscribers.isEmpty == false {
                for subscriber in subscribers {
                    _ = await clientHub.updateSubscription(connectionId: subscriber, conversationId: nil)
                }
            }
            let deleted = ConversationDeletedEvent(conversation_id: snapshot.id)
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
        let change = await clientHub.updateSubscription(connectionId: connectionId, conversationId: event.conversation_id)
        if let conversationId = event.conversation_id {
            if let after = event.after_message_id {
                let snapshots = try await deps.messages.messages(after: after, conversationId: conversationId)
                if snapshots.isEmpty == false {
                    for snapshot in snapshots {
                        try await sendMessageCreated(MessageDTO(snapshot: snapshot), conversationId: conversationId, initiating: connectionId)
                    }
                }
            }
            if change.becameFirstSubscriber {
                if let pair = try await activeStreamingPair(conversationId: conversationId) {
                    try await startInference(conversationId: conversationId, user: MessageDTO(snapshot: pair.user), assistant: MessageDTO(snapshot: pair.assistant))
                }
            }
        }
    }

    private func handleResponseCancel(_ event: ResponseCancelEvent, connectionId: UUID) async throws {
        await responseStore.cancel(responseId: event.response_id)
        guard let context = await responseStore.context(responseId: event.response_id) else { return }
        let snapshot = try await deps.messages.getSnapshot(context.assistantMessageId)
        let base = snapshot ?? MessageSnapshot(
            id: context.assistantMessageId,
            conversationId: context.conversationId,
            role: .assistant,
            text: "",
            createdAt: Date(),
            updatedAt: Date(),
            error: nil
        )
        let now = Date()
        let cancelledMessage = Message(
            id: base.id,
            conversationId: base.conversationId,
            role: base.role,
            text: base.text,
            createdAt: base.createdAt,
            updatedAt: now,
            error: MessageError(message: "Response was cancelled")
        )
        try await deps.messages.upsert(cancelledMessage)
        let dto = MessageDTO(snapshot: cancelledMessage.toSnapshot())
        try await broadcastMessageUpdate(dto, conversationId: context.conversationId)
        let cancelledEvent = ResponseCancelledEvent(response_id: event.response_id)
        try await broadcast(event: cancelledEvent, conversationId: context.conversationId)
        _ = await responseStore.remove(responseId: event.response_id)
        await applyConversationState(context.conversationId, state: .idle)
    }

    private func startInference(conversationId: UUID, user: MessageDTO, assistant: MessageDTO) async throws {
        guard let context = await responseStore.context(for: conversationId) else { return }
        if context.task != nil {
            return
        }
        let responseId = context.responseId
        let assistantId = context.assistantMessageId
        let started = ResponseStartedEvent(response_id: responseId, conversation_id: conversationId, assistant_message_id: assistantId)
        try await broadcast(event: started, conversationId: conversationId)

        let task = Task { [weak self] in
            guard let self else { return }
            do {
                let text = try await self.graphRunner.run(
                    runId: responseId,
                    conversationId: conversationId,
                    userText: user.text
                )
                let now = Date()
                let completedMessage = Message(
                    id: assistantId,
                    conversationId: conversationId,
                    role: .assistant,
                    text: text,
                    createdAt: assistant.created_at,
                    updatedAt: now
                )
                try await self.deps.messages.upsert(completedMessage)
                let dto = MessageDTO(snapshot: completedMessage.toSnapshot())
                let output = ResponseOutputTextEvent(response_id: responseId, text: text)
                try await self.broadcast(event: output, conversationId: conversationId)
                try await self.broadcastMessageUpdate(dto, conversationId: conversationId)
                let completed = ResponseCompletedEvent(response_id: responseId)
                try await self.broadcast(event: completed, conversationId: conversationId)
                await self.applyConversationState(conversationId, state: .idle)
            } catch let error as GraphRunnerError {
                switch error {
                case .cancelled:
                    await self.handleInferenceCancelled(
                        responseId: responseId,
                        conversationId: conversationId,
                        assistantId: assistantId,
                        assistantCreatedAt: assistant.created_at
                    )
                default:
                    await self.handleInferenceFailure(
                        responseId: responseId,
                        conversationId: conversationId,
                        assistantId: assistantId,
                        assistantCreatedAt: assistant.created_at,
                        error: error
                    )
                }
            } catch {
                await self.handleInferenceFailure(
                    responseId: responseId,
                    conversationId: conversationId,
                    assistantId: assistantId,
                    assistantCreatedAt: assistant.created_at,
                    error: error
                )
            }
            _ = await self.responseStore.remove(responseId: responseId)
        }
        await responseStore.attachTask(responseId: responseId, task: task)
    }

    private func handleInferenceCancelled(responseId: String, conversationId: UUID, assistantId: UUID, assistantCreatedAt: Date) async {
        let existing = try? await deps.messages.getSnapshot(assistantId)
        if let snapshot = existing, snapshot.error?.message == "Response was cancelled" {
            return
        }

        let now = Date()
        let cancelled = Message(
            id: assistantId,
            conversationId: existing?.conversationId ?? conversationId,
            role: .assistant,
            text: existing?.text ?? "",
            createdAt: existing?.createdAt ?? assistantCreatedAt,
            updatedAt: now,
            error: MessageError(message: "Response was cancelled")
        )

        try? await deps.messages.upsert(cancelled)
        let dto = MessageDTO(snapshot: cancelled.toSnapshot())
        try? await broadcastMessageUpdate(dto, conversationId: cancelled.conversationId)
        let cancelledEvent = ResponseCancelledEvent(response_id: responseId)
        try? await broadcast(event: cancelledEvent, conversationId: cancelled.conversationId)
        await applyConversationState(cancelled.conversationId, state: .idle)
    }

    private func handleInferenceFailure(responseId: String, conversationId: UUID, assistantId: UUID, assistantCreatedAt: Date, error: Error) async {
        let now = Date()
        let errorPayload = RealtimeErrorPayload(
            message: "Assistant run failed",
            details: [
                "response_id": responseId,
                "description": String(describing: error)
            ]
        )
        let errored = Message(
            id: assistantId,
            conversationId: conversationId,
            role: .assistant,
            text: "",
            createdAt: assistantCreatedAt,
            updatedAt: now,
            error: MessageError(message: errorPayload.message, details: errorPayload.details)
        )
        try? await deps.messages.upsert(errored)
        let dto = MessageDTO(snapshot: errored.toSnapshot())
        try? await broadcastMessageUpdate(dto, conversationId: conversationId)
        let err = ResponseErrorEvent(response_id: responseId, error: errorPayload)
        try? await broadcast(event: err, conversationId: conversationId)
        await applyConversationState(conversationId, state: .error(errorPayload.humanMessage()))
    }

    private func activeStreamingPair(conversationId: UUID) async throws -> (user: MessageSnapshot, assistant: MessageSnapshot)? {
        guard let context = await responseStore.context(for: conversationId) else { return nil }
        guard
            let user = try await deps.messages.getSnapshot(context.userMessageId),
            let assistant = try await deps.messages.getSnapshot(context.assistantMessageId)
        else { return nil }
        return (user: user, assistant: assistant)
    }

    private func sendMessageCreated(_ dto: MessageDTO, conversationId: UUID, initiating: UUID) async throws {
        let event = MessageCreatedEvent(conversation_id: conversationId, message: dto)
        let payload = try RealtimeEventCodec.encodeString(event)
        if let ws = await socketStore.socket(for: initiating) {
            try await ws.send(payload)
        }
        await broadcastPayload(payload, conversationId: conversationId, excluding: initiating)
    }

    private func sendMessageUpdated(_ dto: MessageDTO, conversationId: UUID, initiating: UUID) async throws {
        let event = MessageUpdatedEvent(conversation_id: conversationId, message: dto)
        let payload = try RealtimeEventCodec.encodeString(event)
        if let ws = await socketStore.socket(for: initiating) {
            try await ws.send(payload)
        }
        await broadcastPayload(payload, conversationId: conversationId, excluding: initiating)
    }

    private func broadcastMessageUpdate(_ dto: MessageDTO, conversationId: UUID) async throws {
        let event = MessageUpdatedEvent(conversation_id: conversationId, message: dto)
        let payload = try RealtimeEventCodec.encodeString(event)
        await broadcastPayload(payload, conversationId: conversationId)
    }

    private func broadcast(event: RealtimeEvent, conversationId: UUID, excluding: UUID? = nil) async throws {
        let payload = try RealtimeEventCodec.encodeString(event)
        await broadcastPayload(payload, conversationId: conversationId, excluding: excluding)
    }

    private func broadcastPayload(_ payload: String, conversationId _: UUID, excluding: UUID? = nil) async {
        let sockets = await socketStore.allSockets()
        for (connectionId, socket) in sockets {
            if let excluding, excluding == connectionId { continue }
            do {
                try await socket.send(payload)
            } catch {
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
                await broadcastToAllConnections(event)
            }
        } catch {
            print("[Realtime] Failed to update conversation state for \(conversationId): \(error)")
        }
    }

    private func sendError(msg: String, ws: WebSocket?, details: [String: String]) async {
        let errorPayload = RealtimeErrorPayload(message: msg, details: details)
        let error = ErrorEvent(error: errorPayload)
        let encoded = (try? RealtimeEventCodec.encodeString(error)) ?? ""
        if let ws {
            try? await ws.send(encoded)
        } else {
            let sockets = await socketStore.allSockets()
            for (connectionId, socket) in sockets {
                do {
                    try await socket.send(encoded)
                } catch {
                    await socketStore.remove(id: connectionId)
                }
            }
        }
    }

    private func broadcastToAllConnections(_ event: RealtimeEvent, excluding: UUID? = nil) async {
        guard let payload = try? RealtimeEventCodec.encodeString(event) else { return }
        let sockets = await socketStore.allSockets()
        for (connectionId, socket) in sockets {
            if let excluding, excluding == connectionId { continue }
            do {
                try await socket.send(payload)
            } catch {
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
