import Foundation
import Logging
import Vapor

final class RealtimeRoutes: @unchecked Sendable {
    internal let storage: Storage
    internal let realtime: RealtimeDependencies
    internal let localMessageFacet: LocalMessageFacetClient
    internal let localConversationsFacet: LocalConversationsFacetClient
    internal let clientToolExecutionBroker: ClientToolExecutionBroker
    internal var realtimeContext: LlmRealtimeContext { realtime.context }
    internal var eventEmitter: any RealtimeEventEmitting { realtime.context.eventEmitter }
    internal var runtimeStore: ConversationRuntimeStore { realtime.context.runtimeStore }
    internal var clientHub: ClientHub { realtime.clientHub }
    internal var socketStore: SocketStore { realtime.socketStore }
    internal var capabilitySessions: CapabilitySessionsClient { realtime.context.capabilitySessions }
    internal var capabilitySessionRegistry: CapabilitySessionRegistryClient {
        realtime.context.capabilitySessionRegistry
    }
    internal let logger = Logger(label: "RealtimeRoutes")
    internal let serverPasswordRef = RealtimeServerPassword.keychainRef
    internal var registryEventsTask: Task<Void, Never>?


    init(
        storage: Storage,
        realtimeDeps: RealtimeDependencies,
        localMessageFacet: LocalMessageFacetClient,
        localConversationsFacet: LocalConversationsFacetClient,
        clientToolExecutionBroker: ClientToolExecutionBroker
    ) {
        self.storage = storage
        self.realtime = realtimeDeps
        self.localMessageFacet = localMessageFacet
        self.localConversationsFacet = localConversationsFacet
        self.clientToolExecutionBroker = clientToolExecutionBroker
        registryEventsTask = Task { [weak self] in
            await self?.observeCapabilityRegistryEvents()
        }
    }

    deinit {
        registryEventsTask?.cancel()
    }

    func registerConnection(ws: WebSocket) async -> UUID {
        let clientId = await clientHub.register()
        await socketStore.set(ws, for: clientId)
        let activeConnections = await clientHub.connectionCount()
        logger.debug(
            "Registered realtime connection",
            metadata: [
                "clientId": .string(clientId.uuidString),
                "activeConnections": .stringConvertible(activeConnections)
            ]
        )
        return clientId
    }

    func unregisterConnection(clientId: UUID) async {
        await clientToolExecutionBroker.cancelPending(for: clientId)
        await socketStore.remove(id: clientId)
        _ = await clientHub.unregister(clientId: clientId)
        let activeConnections = await clientHub.connectionCount()
        logger.debug(
            "Unregistered realtime connection",
            metadata: [
                "clientId": .string(clientId.uuidString),
                "activeConnections": .stringConvertible(activeConnections)
            ]
        )
    }

    func authorize(request: Request) -> Bool {
        guard
            let stored = currentServerPassword()?.trimmingCharacters(in: .whitespacesAndNewlines),
            stored.isEmpty == false
        else {
            return true
        }

        guard let provided = bearerToken(from: request) else {
            logger.warning("Rejecting attachments upload: missing password header")
            return false
        }

        guard timingSafeEquals(provided, stored) else {
            logger.warning("Rejecting attachments upload: invalid password")
            return false
        }

        return true
    }

    func authorize(request: Request, ws: WebSocket) -> Bool {
        guard authorize(request: request) else {
            logger.warning("Rejecting realtime connection: unauthorized")
            _ = ws.close(code: .policyViolation)
            return false
        }

        return true
    }

    func sendReady(ws: WebSocket, clientId: UUID) async {
        let event = RealtimeReadyEvent()
        await ws.emitSilently(
            event,
            logger: logger,
            metadata: ["clientId": .string(clientId.uuidString)]
        )
    }

    func closeAllConnections(reason: String?) async {
        let sockets = await socketStore.allSockets()
        guard sockets.isEmpty == false else { return }
        for (clientId, socket) in sockets {
            await clientToolExecutionBroker.cancelPending(for: clientId)
            var metadata: Logger.Metadata = [
                "clientId": .string(clientId.uuidString)
            ]
            if let reason {
                metadata["reason"] = .string(reason)
            }
            logger.info("Closing realtime connection", metadata: metadata)
            // Clear server-side state even if onClose doesn't fire.
            await socketStore.remove(id: clientId)
            _ = await clientHub.unregister(clientId: clientId)
            _ = try? await socket.close(code: .goingAway)
        }
    }

    func handleInbound(text: String, ws: WebSocket, clientId: UUID) async {
        let raw = Data(text.utf8)
        let inboundRequestID = requestIDString(from: raw)

        if let unknownType = unknownInboundEventType(from: raw) {
            logger.info(
                "Unsupported inbound realtime event type",
                metadata: [
                    "clientId": .string(clientId.uuidString),
                    "eventType": .string(unknownType)
                ]
            )
            await handleUnknownInboundEventType(
                unknownType,
                ws: ws,
                clientId: clientId,
                requestId: inboundRequestID
            )
            return
        }

        do {
            logger.debug(
                "realtime_inbound_text_received",
                metadata: [
                    "clientId": .string(clientId.uuidString),
                    "payloadBytes": .stringConvertible(text.utf8.count)
                ]
            )
            let event = try RealtimeEventCodec.decode(raw)
            try await handleInbound(event: event, ws: ws, clientId: clientId)
        } catch {
            var metadata: Logger.Metadata = [
                "clientId": .string(clientId.uuidString),
                "parseError": .string(String(describing: error)),
                "payloadEncoding": .string("utf8")
            ]
            let summary = LogRedactor.summarize(
                raw,
                includePreview: LogRedactor.unsafeLogsEnabled
            )
            metadata.merge(summary.metadata) { _, new in new }
            logger.error("Failed to decode inbound event", metadata: metadata)

            let payloadHash: String
            if case let .string(value) = summary.metadata["payloadSHA256"] {
                payloadHash = value
            } else {
                payloadHash = ""
            }

            let payloadPrefix: String
            if case let .string(value) = summary.metadata["payloadPrefixHex"] {
                payloadPrefix = value
            } else {
                payloadPrefix = ""
            }

            let appError = AppError(
                code: .realtime(.invalidPayload),
                context: .realtimeWebSocket,
                details: AppErrorDetails([
                    "error": String(describing: error),
                    "payload_bytes": "\(raw.count)",
                    "payload_sha256": payloadHash,
                    "payload_prefix_hex": payloadPrefix,
                    "payload_encoding": "utf8"
                ])
            )
            let errorEvent = ErrorEvent(
                error: RealtimeErrorPayload.from(appError: appError, requestID: inboundRequestID)
            )
            try? await ws.emit(
                errorEvent,
                logger: logger,
                metadata: ["clientId": .string(clientId.uuidString)]
            )
        }
    }

    internal func handleInbound(event: any RealtimeEvent, ws: WebSocket, clientId: UUID) async throws {
        switch type(of: event).eventType {
        case .clientToolsUpdated:
            guard let ev = event as? ClientToolsUpdatedEvent else { return }
            await handleClientToolsUpdated(ev, clientId: clientId)
        case .toolExecuteResult:
            guard let ev = event as? ToolExecuteResultEvent else { return }
            await clientToolExecutionBroker.handleResult(clientId: clientId, event: ev)
        case .toolExecuteError:
            guard let ev = event as? ToolExecuteErrorEvent else { return }
            await clientToolExecutionBroker.handleError(clientId: clientId, event: ev)
        case .conversationItemUpdateRequest:
            guard let ev = event as? ConversationItemUpdateRequestEvent else { return }
            try await handleConversationItemUpdate(ev, ws: ws, clientId: clientId)
        case .conversationResponseCreate:
            guard let ev = event as? ConversationResponseCreateEvent else { return }
            await handleConversationResponseCreate(ev, clientId: clientId)
        case .conversationResponseCancel:
            guard let ev = event as? ConversationResponseCancelRequestEvent else { return }
            await handleConversationResponseCancel(ev, clientId: clientId)
        case .conversationToolsSkip:
            guard let ev = event as? ConversationToolsSkipEvent else { return }
            await handleConversationToolsSkip(ev, clientId: clientId)
        case .conversationHistoryRequest:
            guard let ev = event as? ConversationHistoryRequestEvent else { return }
            try await handleHistoryRequest(ev, ws: ws)
        case .historySyncRequest:
            guard let ev = event as? HistorySyncRequestEvent else { return }
            try await handleHistorySyncRequest(ev, ws: ws)
        case .attachmentSyncPreflightRequest:
            guard let ev = event as? AttachmentSyncPreflightRequestEvent else { return }
            try await handleAttachmentSyncPreflightRequest(ev, ws: ws)
        case .conversationSubscribe:
            guard let ev = event as? ConversationSubscribeEvent else { return }
            try await handleConversationSubscribe(ev, clientId: clientId, ws: ws)
        case .conversationListRequest:
            guard let ev = event as? ConversationListRequestEvent else { return }
            try await handleConversationListRequest(ev, ws: ws)
        case .conversationRenameRequest:
            guard let ev = event as? ConversationRenameRequestEvent else { return }
            try await handleConversationRename(ev, ws: ws, clientId: clientId)
        case .conversationDeleteRequest:
            guard let ev = event as? ConversationDeleteRequestEvent else { return }
            try await handleConversationDelete(ev, ws: ws, clientId: clientId)
        case .conversationTitleRegenerateRequest:
            guard let ev = event as? ConversationTitleRegenerateRequestEvent else { return }
            await handleConversationTitleRegenerate(ev, clientId: clientId)
        case .providerProbeRequest:
            guard let req = event as? ProviderProbeRequestEvent else { return }
            try await handleProbe(req, ws: ws)
        case .providerTagsRequest:
            guard let req = event as? ProviderTagsRequestEvent else { return }
            logger.debug(
                "provider_tags_request_received",
                metadata: ["requestId": .string(req.request_id)]
            )
            try await handleTagsRequest(req, ws: ws)
        default:
            logger.info(
                "Unsupported inbound realtime event",
                metadata: [
                    "event": .string(type(of: event).eventType.rawValue),
                    "clientId": .string(clientId.uuidString)
                ]
            )
            await handleUnsupportedInboundEvent(
                eventType: type(of: event).eventType,
                ws: ws,
                clientId: clientId,
                requestId: requestIDString(from: event)
            )
        }
    }

    internal func handleClientToolsUpdated(
        _ event: ClientToolsUpdatedEvent,
        clientId: UUID
    ) async {
        await clientHub.updateClientTools(
            clientId: clientId,
            toolsEnabled: event.tools_enabled,
            tools: event.tools,
            useServerTools: event.use_server_tools
        )
        logger.info(
            "client_tools_updated",
            metadata: [
                "clientId": .string(clientId.uuidString),
                "toolsEnabled": .stringConvertible(event.tools_enabled),
                "toolCount": .stringConvertible(event.tools.count),
                "enabledToolCount": .stringConvertible(event.tools.filter(\.enabled).count),
                "useServerTools": .stringConvertible(event.use_server_tools)
            ]
        )
    }

    internal func handleConversationToolsSkip(
        _ event: ConversationToolsSkipEvent,
        clientId: UUID
    ) async {
        let activeResponseID: UUID?
        if let responseID = event.response_id {
            activeResponseID = responseID
        } else {
            activeResponseID = await runtimeStore.activeResponseID(for: event.conversation_id)
        }
        let didMarkSkip = await runtimeStore.requestToolSkip(
            conversationId: event.conversation_id,
            responseID: event.response_id
        )
        if didMarkSkip, let activeResponseID {
            let pendingClientIDs = await clientToolExecutionBroker.pendingClientIDs(responseID: activeResponseID)
            if pendingClientIDs.isEmpty == false {
                await emitConversationToolsSkip(
                    ConversationToolsSkipEvent(
                        conversation_id: event.conversation_id,
                        response_id: activeResponseID
                    ),
                    clientIDs: pendingClientIDs
                )
            }
            await clientToolExecutionBroker.skipPending(responseID: activeResponseID)
        }
        var metadata: Logger.Metadata = [
            "clientId": .string(clientId.uuidString),
            "conversationId": .string(event.conversation_id.uuidString),
            "didMarkSkip": .stringConvertible(didMarkSkip)
        ]
        if let responseID = event.response_id {
            metadata["responseId"] = .string(responseID.uuidString)
        }
        logger.info("conversation_tools_skip_received", metadata: metadata)
    }
}
