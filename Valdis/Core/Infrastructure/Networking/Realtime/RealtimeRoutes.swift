import Foundation
import Vapor
import Logging

final class RealtimeRoutes: @unchecked Sendable {
    private let deps: AppDependencies
    private let selection: SelectionContext
    private let graphRunner: GraphRunner
    private let clientHub: ClientHub
    private let inferenceStore: InferenceContextStore
    private let socketStore: SocketStore
    private let eventEmitter: any RealtimeEventEmitting
    private let uuidGenerator: UUIDGenerator
    private let dateProvider: DateProvider
    private let makeActiveLLMProvider: () async throws -> LLMProvider?
    private let logger = Logger(label: "RealtimeRoutes")


    init(
        deps: AppDependencies,
        selection: SelectionContext,
        graphRunner: GraphRunner,
        clientHub: ClientHub,
        socketStore: SocketStore,
        inferenceStore: InferenceContextStore,
        eventEmitter: any RealtimeEventEmitting,
        uuidGenerator: UUIDGenerator,
        dateProvider: DateProvider,
        providerResolver: (() async throws -> LLMProvider?)? = nil
    ) {
        self.deps = deps
        self.selection = selection
        self.graphRunner = graphRunner
        self.clientHub = clientHub
        self.socketStore = socketStore
        self.inferenceStore = inferenceStore
        self.eventEmitter = eventEmitter
        self.uuidGenerator = uuidGenerator
        self.dateProvider = dateProvider

        if let providerResolver {
            self.makeActiveLLMProvider = providerResolver
        } else {
            self.makeActiveLLMProvider = { [
                deps,
                selection,
                inferenceStore,
                graphRunner,
                eventEmitter,
                uuidGenerator,
                dateProvider
            ] in
                guard let (resolvedProvider, activeSelection) = await MainActor.run({
                    deps.acquireCurrentLLM(from: selection)
                }) else {
                    return nil
                }

                guard let providerInstance = await MainActor.run({ selection.llmProvider }),
                      providerInstance.id == activeSelection.instanceId else {
                    return nil
                }

                _ = resolvedProvider

                return try ProviderFactory.makeLLM(
                    kind: providerInstance.providerKind,
                    baseURL: providerInstance.baseURL,
                    keychainRef: providerInstance.keychainRef,
                    conversationRepo: deps.conversations,
                    messageRepo: deps.messages,
                    inferenceStore: inferenceStore,
                    graphRunner: graphRunner,
                    uuidGenerator: uuidGenerator,
                    dateProvider: dateProvider,
                    eventEmitter: eventEmitter
                )
            }
        }

        Task {
            do {
                try await deps.conversations.resetStreamingStates()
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

    private func handleInbound(event: RealtimeEvent, ws: WebSocket, connectionId: UUID) async throws {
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

    private func legacyHandle(event: RealtimeEvent, ws: WebSocket) async throws {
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
            if try await deps.conversations.snapshot(event.conversation_id) == nil {
                logger.debug(
                    "Creating conversation record",
                    metadata: ["conversationId": .string(event.conversation_id.uuidString)]
                )
                try await deps.conversations.create(
                    id: event.conversation_id,
                    createdAt: now,
                    state: .idle
                )
            } else {
                logger.debug(
                    "Conversation already exists",
                    metadata: ["conversationId": .string(event.conversation_id.uuidString)]
                )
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
            logger.debug(
                "Broadcasting conversation.created",
                metadata: ["conversationId": .string(event.conversation_id.uuidString)]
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

    func handleProviderResponseCreate(_ event: ProviderResponseCreateEvent, connectionId: UUID) async {
        logger.debug(
            "Delegating provider response",
            metadata: ["connectionId": .string(connectionId.uuidString)]
        )
        do {
            guard let provider = try await makeActiveLLMProvider() else {
                await eventEmitter.sendError(
                    msg: "LLM provider not configured",
                    ws: nil,
                    connectionId: connectionId,
                    details: [
                        "conversation_id": event.conversation_id.uuidString,
                        "type": RealtimeEventType.providerResponseCreate.rawValue
                    ]
                )
                return
            }
            await provider.handleProviderResponseCreate(event, connectionId: connectionId)
        } catch {
            let details: [String: String] = [
                "error": String(describing: error),
                "conversation_id": event.conversation_id.uuidString,
                "type": RealtimeEventType.providerResponseCreate.rawValue
            ]
            await eventEmitter.sendError(
                msg: "Failed to handle provider.response.create",
                ws: nil,
                connectionId: connectionId,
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
            let snapshots = try await deps.conversations.listOrderedByActivity()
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
            guard let snapshot = try await deps.conversations.rename(event.conversation_id, title: normalized) else {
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
            await inferenceStore.cancel(conversationId: conversationId)

            guard let snapshot = try await deps.conversations.delete(conversationId) else {
                await eventEmitter.sendError(
                    msg: "Conversation not found",
                    ws: ws,
                    connectionId: connectionId,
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
            let snapshots = try await deps.messages.messages(since: after, conversationId: conversationId)
            if snapshots.isEmpty == false {
                for snapshot in snapshots {
                    try await eventEmitter.sendConversationMessageCreated(MessageDTO(snapshot: snapshot), conversationId: conversationId, initiating: connectionId)
                }
            }
        }
    }

    private func handleProbe(_ req: ProviderProbeRequestEvent, ws: WebSocket) async throws {
        let llmProvider: (any LLMProvider)?

        switch req.provider_kind {
        case "ollama":
            llmProvider = try? deps.makeLLMProvider(
                kind: .ollama,
                baseURL: req.baseURL,
                keychainRef: req.keychain_ref,
                credentials: req.bearer
            )
        default:
            await eventEmitter.sendError(msg: "Unsupported provider", ws: ws, connectionId: nil, details: ["provider_kind": req.provider_kind])
            return
        }

        do {
            try await llmProvider?.probeConnection()
            let out = ProviderProbeResponseEvent(
                request_id: req.request_id,
                provider_kind: req.provider_kind,
                ok: true
            )
            logger.debug(
                "Sending provider probe response",
                metadata: ["requestId": .string(req.request_id.uuidString)]
            )
            try await ws.send(RealtimeEventCodec.encodeString(out))
        } catch {
            await eventEmitter.sendError(
                msg: "Probe failed",
                ws: ws,
                connectionId: nil,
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
            logger.debug(
                "Sending provider model list response",
                metadata: [
                    "requestId": .string(req.request_id.uuidString),
                    "modelCount": .stringConvertible(modelNames.count)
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

