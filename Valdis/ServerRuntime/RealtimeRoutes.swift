import CryptoKit
import Foundation
import ImageIO
import Logging
import UniformTypeIdentifiers
import Vapor

final class RealtimeRoutes: @unchecked Sendable {
    private let storage: Storage
    private let realtime: RealtimeDependencies
    private let localMessageFacet: LocalMessageFacetClient
    private let localConversationsFacet: LocalConversationsFacetClient
    private var realtimeContext: LlmRealtimeContext { realtime.context }
    private var eventEmitter: any RealtimeEventEmitting { realtime.context.eventEmitter }
    private var runtimeStore: ConversationRuntimeStore { realtime.context.runtimeStore }
    private var clientHub: ClientHub { realtime.clientHub }
    private var socketStore: SocketStore { realtime.socketStore }
    private var capabilitySessions: CapabilitySessionsClient { realtime.context.capabilitySessions }
    private var capabilitySessionRegistry: CapabilitySessionRegistryClient {
        realtime.context.capabilitySessionRegistry
    }
    private let logger = Logger(label: "RealtimeRoutes")
    private let serverPasswordRef = RealtimeServerPassword.keychainRef
    @MainActor private var pendingItemChunks: [UUID: ConversationItemsChunk] = [:]
    private var registryEventsTask: Task<Void, Never>?


    init(
        storage: Storage,
        realtimeDeps: RealtimeDependencies,
        localMessageFacet: LocalMessageFacetClient,
        localConversationsFacet: LocalConversationsFacetClient
    ) {
        self.storage = storage
        self.realtime = realtimeDeps
        self.localMessageFacet = localMessageFacet
        self.localConversationsFacet = localConversationsFacet
        registryEventsTask = Task { [weak self] in
            await self?.observeCapabilityRegistryEvents()
        }
    }

    deinit {
        registryEventsTask?.cancel()
    }

    @MainActor
    func handleConversationResponseCreate(_ event: ConversationResponseCreateEvent, clientId: UUID) async {
        let conversationId = event.conversation_id
        logger.debug(
            "Handling conversation.response.create",
            metadata: [
                "clientId": .string(clientId.uuidString),
                "conversationId": .string(conversationId.uuidString),
                "requestId": .string(event.request_id.uuidString),
                "responseId": .string(event.response_id.uuidString)
            ]
        )

        guard let sessionState = await validateActiveLlmState(
            clientId: clientId,
            eventType: .conversationResponseCreate,
            conversationId: conversationId,
            requestId: event.request_id,
            responseId: event.response_id
        ) else { return }

        let promptMode = event.prompt_mode ?? .text

        let request = LocalMessageRequest(
            session: sessionState,
            conversationID: conversationId,
            items: [],
            model: event.model,
            params: event.params,
            source: .realtime,
            replyTo: event.reply_to,
            requestID: event.request_id,
            responseID: event.response_id,
            promptMode: promptMode,
            languageCode: event.language_code,
            voiceGenderHint: event.voice_gender_hint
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
            await emitError(
                error.localizedDescription,
                ws: nil,
                clientId: clientId,
                conversationId: conversationId,
                details: [
                    "conversation_id": conversationId.uuidString,
                    "type": RealtimeEventType.conversationResponseCreate.rawValue
                ]
            )
        }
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

    struct AttachmentUploadMultipartForm: Content {
        var conversation_id: UUID
        var attachment_id: UUID
        var file: File
    }

    struct DownloadedAttachmentPayload: Sendable {
        var bytes: Data
        var mimeType: String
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

    func handleAttachmentUpload(_ request: Request) async throws -> AttachmentUploadAckPayload {
        let payload = try request.content.decode(AttachmentUploadMultipartForm.self)
        let attachmentID = payload.attachment_id
        guard let bytes = payload.file.data.getData(
            at: payload.file.data.readerIndex,
            length: payload.file.data.readableBytes
        ) else {
            throw Abort(.badRequest, reason: "Attachment payload is empty.")
        }
        return try await ingestAttachmentUpload(
            conversationID: payload.conversation_id,
            attachmentID: attachmentID,
            bytes: bytes,
            providedMimeType: payload.file.contentType?.description
        )
    }

    func handleAttachmentDownload(_ request: Request) async throws -> Response {
        guard let attachmentID = request.parameters.get("attachment_id", as: UUID.self) else {
            throw Abort(.badRequest, reason: "Invalid attachment id.")
        }
        let payload = try await downloadAttachmentPayload(attachmentID: attachmentID)
        var headers = HTTPHeaders()
        headers.replaceOrAdd(name: .contentType, value: payload.mimeType)
        headers.replaceOrAdd(name: "x-attachment-id", value: attachmentID.uuidString.lowercased())
        return Response(
            status: .ok,
            headers: headers,
            body: .init(data: payload.bytes)
        )
    }

    func downloadAttachmentPayload(attachmentID: UUID) async throws -> DownloadedAttachmentPayload {
        guard let snapshot = try await storage.attachments.snapshot(attachmentID) else {
            throw Abort(.notFound, reason: "Attachment is missing.")
        }
        let relativePath = snapshot.originalRelativePath
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard relativePath.isEmpty == false else {
            throw Abort(.notFound, reason: "Attachment file path is missing.")
        }
        guard let rootURL = AttachmentFileCleanup.attachmentsRootURL(createIfMissing: false) else {
            throw Abort(.internalServerError, reason: "Attachments root is unavailable.")
        }

        let fileURL = rootURL.appendingPathComponent(relativePath, isDirectory: false)
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            throw Abort(.notFound, reason: "Attachment file not found.")
        }

        let bytes = try Data(contentsOf: fileURL)
        let mimeType = normalizedMIMEType(preferred: snapshot.mimeType, fallback: nil)
        return DownloadedAttachmentPayload(bytes: bytes, mimeType: mimeType)
    }

    func ingestAttachmentUpload(
        conversationID: UUID,
        attachmentID: UUID,
        bytes: Data,
        providedMimeType: String?
    ) async throws -> AttachmentUploadAckPayload {
        let existing = try await storage.attachments.snapshot(attachmentID)
        if let existing,
           existing.conversationId != IdGenerator.null,
           existing.conversationId != conversationID {
            throw Abort(
                .conflict,
                reason: "Attachment belongs to another conversation."
            )
        }
        let rootURL = AttachmentFileCleanup.attachmentsRootURL(createIfMissing: true)
        guard let rootURL else {
            throw Abort(.internalServerError, reason: "Attachments root is unavailable.")
        }

        let inferred = inferImageMetadata(from: bytes)
        let normalizedMime = normalizedMIMEType(
            preferred: providedMimeType,
            fallback: inferred.mimeType
        )
        let fileExtension = preferredExtension(
            mimeType: normalizedMime,
            fallback: inferred.fileExtension
        )

        let finalRelativePath = "images/\(attachmentID.uuidString.lowercased()).\(fileExtension)"
        let tempRelativePath = "tmp/\(attachmentID.uuidString.lowercased())-\(UUID().uuidString.lowercased()).part"
        let finalURL = rootURL.appendingPathComponent(finalRelativePath, isDirectory: false)
        let tempURL = rootURL.appendingPathComponent(tempRelativePath, isDirectory: false)
        try ensureParentDirectory(for: tempURL)
        try ensureParentDirectory(for: finalURL)
        try bytes.write(to: tempURL, options: .atomic)
        do {
            try promoteUploadedFile(tempURL: tempURL, finalURL: finalURL)
        } catch {
            try? FileManager.default.removeItem(at: tempURL)
            throw error
        }

        let snapshot = AttachmentSnapshot(
            id: attachmentID,
            conversationId: conversationID,
            kind: .image,
            mimeType: normalizedMime,
            width: inferred.width,
            height: inferred.height,
            byteSize: Int64(bytes.count),
            sha256: sha256Hex(bytes),
            originalRelativePath: finalRelativePath,
            previewRelativePath: "",
            createdAt: existing?.createdAt ?? Date(),
            caption: existing?.caption ?? ""
        )
        try await storage.attachments.upsert(snapshot)

        if let existing, existing.originalRelativePath != finalRelativePath {
            let oldRelativePath = existing.originalRelativePath.trimmingCharacters(in: .whitespacesAndNewlines)
            if oldRelativePath.isEmpty == false {
                let oldURL = rootURL.appendingPathComponent(oldRelativePath, isDirectory: false)
                if oldURL != finalURL {
                    try? FileManager.default.removeItem(at: oldURL)
                }
            }
        }

        logger.info(
            "Attachment upload ingested",
            metadata: [
                "attachmentId": .string(attachmentID.uuidString),
                "byteSize": .stringConvertible(bytes.count),
                "mimeType": .string(normalizedMime)
            ]
        )

        return AttachmentUploadAckPayload(attachment_id: attachmentID)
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
        do {
            logger.debug(
                "realtime_inbound_text_received",
                metadata: [
                    "clientId": .string(clientId.uuidString),
                    "payloadBytes": .stringConvertible(text.utf8.count)
                ]
            )
            let data = Data(text.utf8)
            let event = try RealtimeEventCodec.decode(data)
            try await handleInbound(event: event, ws: ws, clientId: clientId)
        } catch {
            let raw = Data(text.utf8)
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

            let errorEvent = ErrorEvent(
                error: RealtimeErrorPayload(
                    message: "Failed to decode event",
                    details: [
                        "error": String(describing: error),
                        "payload_bytes": "\(raw.count)",
                        "payload_sha256": payloadHash,
                        "payload_prefix_hex": payloadPrefix,
                        "payload_encoding": "utf8"
                    ]
                )
            )
            try? await ws.emit(
                errorEvent,
                logger: logger,
                metadata: ["clientId": .string(clientId.uuidString)]
            )
        }
    }

    private func handleInbound(event: any RealtimeEvent, ws: WebSocket, clientId: UUID) async throws {
        switch type(of: event).eventType {
        case .conversationItemsCreate:
            guard let ev = event as? ConversationItemsCreateEvent else { return }
            await handleConversationItemsCreate(ev, clientId: clientId)
        case .conversationItemUpdateRequest:
            guard let ev = event as? ConversationItemUpdateRequestEvent else { return }
            try await handleConversationItemUpdate(ev, ws: ws, clientId: clientId)
        case .conversationResponseCreate:
            guard let ev = event as? ConversationResponseCreateEvent else { return }
            await handleConversationResponseCreate(ev, clientId: clientId)
        case .conversationResponseCancel:
            guard let ev = event as? ConversationResponseCancelRequestEvent else { return }
            await handleConversationResponseCancel(ev, clientId: clientId)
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
                "No handler for realtime event",
                metadata: ["event": .string(type(of: event).eventType.rawValue)]
            )
            break
        }
    }

    private func handleConversationItemUpdate(
        _ event: ConversationItemUpdateRequestEvent,
        ws: WebSocket,
        clientId: UUID
    ) async throws {
        let conversationId = event.conversation_id
        let messageId = event.message_id
        let requestId = event.request_id
        let trimmedText = event.text.trimmingCharacters(in: .whitespacesAndNewlines)

        guard trimmedText.isEmpty == false else {
            await emitError(
                "Message text is required",
                ws: ws,
                clientId: clientId,
                conversationId: conversationId,
                details: [
                    "conversation_id": conversationId.uuidString,
                    "message_id": messageId.uuidString,
                    "type": RealtimeEventType.conversationItemUpdateRequest.rawValue,
                    "request_id": requestId.uuidString
                ]
            )
            return
        }

        let editRequest = LocalMessageEditRequest(
            conversationID: conversationId,
            messageID: messageId,
            text: trimmedText,
            attachmentIDs: event.attachment_ids,
            requestID: requestId
        )
        do {
            try await localMessageFacet.edit(editRequest)
        } catch {
            await emitError(
                error.localizedDescription,
                ws: ws,
                clientId: clientId,
                conversationId: conversationId,
                details: [
                    "conversation_id": conversationId.uuidString,
                    "message_id": messageId.uuidString,
                    "type": RealtimeEventType.conversationItemUpdateRequest.rawValue,
                    "request_id": requestId.uuidString
                ]
            )
            return
        }

        if let responseEnvelope = event.create_response {
            guard let sessionState = await validateActiveLlmState(
                clientId: clientId,
                eventType: .conversationItemUpdateRequest,
                conversationId: conversationId,
                requestId: requestId,
                responseId: responseEnvelope.response_id,
                requireConnected: false
            ) else { return }
            let responseEvent = ConversationItemsCreateEvent(
                request_id: requestId,
                conversation_id: conversationId,
                items: [],
                create_response: responseEnvelope
            )
            await startResponse(
                responseEnvelope,
                for: responseEvent,
                sessionState: sessionState,
                clientId: clientId
            )
        }
    }

    func handleConversationResponseCancel(
        _ event: ConversationResponseCancelRequestEvent,
        clientId: UUID
    ) async {
        let conversationId = event.conversation_id
        logger.debug(
            "Handling conversation.response.cancel",
            metadata: [
                "clientId": .string(clientId.uuidString),
                "conversationId": .string(conversationId.uuidString)
            ]
        )
        await localMessageFacet.cancelActiveInference(conversationId)
    }

    @MainActor
    func handleConversationItemsCreate(_ event: ConversationItemsCreateEvent, clientId: UUID) async {
        let conversationId = event.conversation_id
        logger.debug(
            "Handling conversation.items.create",
            metadata: [
                "clientId": .string(clientId.uuidString),
                "conversationId": .string(conversationId.uuidString),
                "itemCount": .stringConvertible(event.items.count),
                "requestId": .string(event.request_id.uuidString)
            ]
        )

        guard let resolvedEvent = mergeItemChunks(event, clientId: clientId) else {
            return
        }

        guard let sessionState = await capabilitySessions.current(.llm) else {
            await emitSessionError(
                .notSelected,
                clientId: clientId,
                conversationId: resolvedEvent.conversation_id,
                eventType: .conversationItemsCreate,
                requestId: resolvedEvent.request_id,
                responseId: nil
            )
            return
        }

        guard let provider = sessionState.provider else {
            await emitSessionError(
                .notSelected,
                clientId: clientId,
                conversationId: resolvedEvent.conversation_id,
                eventType: .conversationItemsCreate,
                requestId: resolvedEvent.request_id,
                responseId: nil
            )
            return
        }

        if provider.conversationAuthority.isServerBacked {
            await emitSessionError(
                .serverBackedProvider(provider.providerKind),
                clientId: clientId,
                conversationId: resolvedEvent.conversation_id,
                eventType: .conversationItemsCreate,
                requestId: resolvedEvent.request_id,
                responseId: nil
            )
            return
        }

        if sessionState.phase == .failed {
            await emitSessionError(
                .notReady(sessionState.phase),
                clientId: clientId,
                conversationId: resolvedEvent.conversation_id,
                eventType: .conversationItemsCreate,
                requestId: resolvedEvent.request_id,
                responseId: nil
            )
            return
        }

        let request = LocalMessageRequest(
            session: sessionState,
            conversationID: resolvedEvent.conversation_id,
            items: resolvedEvent.items,
            model: nil,
            params: nil,
            source: .realtime,
            requestID: resolvedEvent.request_id,
            responseID: nil,
            promptMode: resolvedEvent.create_response?.prompt_mode ?? .text,
            voiceGenderHint: resolvedEvent.create_response?.voice_gender_hint
        )

        do {
            try await localMessageFacet.ingest(request)
        } catch {
            logger.error(
                "Local facet failed",
                metadata: [
                    "conversationId": .string(resolvedEvent.conversation_id.uuidString),
                    "error": .string(String(describing: error))
                ]
            )
            await emitError(
                error.localizedDescription,
                ws: nil,
                clientId: clientId,
                conversationId: resolvedEvent.conversation_id,
                details: [
                    "conversation_id": resolvedEvent.conversation_id.uuidString,
                    "type": RealtimeEventType.conversationItemsCreate.rawValue
                ]
            )
            return
        }

        guard let responseEnvelope = resolvedEvent.create_response else {
            logger.info(
                "conversation.items.create missing create_response payload",
                metadata: [
                    "clientId": .string(clientId.uuidString),
                    "conversationId": .string(resolvedEvent.conversation_id.uuidString),
                    "requestId": .string(resolvedEvent.request_id.uuidString)
                ]
            )
            return
        }

        await startResponse(
            responseEnvelope,
            for: resolvedEvent,
            sessionState: sessionState,
            clientId: clientId
        )
    }

    @MainActor
    private func mergeItemChunks(
        _ event: ConversationItemsCreateEvent,
        clientId: UUID
    ) -> ConversationItemsCreateEvent? {
        let requestID = event.request_id
        let conversationID = event.conversation_id
        let isChunked = event.has_more || pendingItemChunks[requestID] != nil

        guard isChunked else { return event }

        if let pending = pendingItemChunks[requestID], pending.conversationID != conversationID {
            logger.error(
                "conversation.items.create chunk conversation mismatch",
                metadata: [
                    "clientId": .string(clientId.uuidString),
                    "conversationId": .string(conversationID.uuidString),
                    "pendingConversationId": .string(pending.conversationID.uuidString),
                    "requestId": .string(requestID.uuidString)
                ]
            )
            pendingItemChunks.removeValue(forKey: requestID)
            return nil
        }

        var pending = pendingItemChunks[requestID] ?? ConversationItemsChunk(
            conversationID: conversationID,
            items: [],
            response: nil
        )
        pending.items.append(contentsOf: event.items)
        if let response = event.create_response {
            pending.response = response
        }

        if event.has_more {
            pendingItemChunks[requestID] = pending
            return nil
        }

        pendingItemChunks.removeValue(forKey: requestID)

        return ConversationItemsCreateEvent(
            request_id: requestID,
            conversation_id: conversationID,
            items: pending.items,
            create_response: pending.response ?? event.create_response
        )
    }

    @MainActor
    private func startResponse(
        _ envelope: ConversationItemsCreateEvent.ResponseEnvelope,
        for event: ConversationItemsCreateEvent,
        sessionState: SessionState,
        clientId: UUID
    ) async {
        let conversationId = event.conversation_id
        let promptMode = envelope.prompt_mode ?? .text

        let request = LocalMessageRequest(
            session: sessionState,
            conversationID: conversationId,
            items: [],
            model: envelope.model,
            params: envelope.params,
            source: .realtime,
            replyTo: envelope.reply_to,
            requestID: event.request_id,
            responseID: envelope.response_id,
            promptMode: promptMode,
            languageCode: envelope.language_code,
            voiceGenderHint: envelope.voice_gender_hint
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
            await emitError(
                error.localizedDescription,
                ws: nil,
                clientId: clientId,
                conversationId: conversationId,
                details: [
                    "conversation_id": conversationId.uuidString,
                    "type": RealtimeEventType.conversationItemsCreate.rawValue
                ]
            )
        }
    }


    private func handleHistoryRequest(_ event: ConversationHistoryRequestEvent, ws: WebSocket) async throws {
        do {
            let snapshots = try await storage.messages.orderedMessages(conversationId: event.conversation_id)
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
            await emitError(
                "Failed to load history",
                ws: ws,
                clientId: nil,
                conversationId: event.conversation_id,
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

            let payloadLimit = event.payload_limit_bytes > 0
                ? event.payload_limit_bytes
                : 0
            let chunker = HistorySyncResponseChunker(payloadLimit: payloadLimit)

            if outgoing.isEmpty {
                let response = HistorySyncResponseEvent(
                    request_id: event.request_id,
                    conversation_id: conversationId,
                    cursor: responseCursor,
                    messages: [],
                    has_more: false
                )
                var metadata: Logger.Metadata = [
                    "requestId": .string(event.request_id.uuidString),
                    "conversationId": .string(conversationId.uuidString),
                    "chunkIndex": .stringConvertible(0),
                    "chunkSize": .stringConvertible(0),
                    "hasMore": .stringConvertible(false),
                    "payloadLimitBytes": .stringConvertible(payloadLimit)
                ]
                if let payloadBytes = payloadSizeBytes(response) {
                    metadata["payloadBytes"] = .stringConvertible(payloadBytes)
                }
                try await ws.emit(
                    response,
                    logger: logger,
                    metadata: metadata
                )
            } else {
                var startIndex = outgoing.startIndex
                var chunkIndex = 0
                repeat {
                    let chunk = try chunker.chunk(
                        requestID: event.request_id,
                        conversationID: conversationId,
                        cursor: responseCursor,
                        messages: outgoing,
                        startIndex: startIndex
                    )
                    guard chunk.consumed > 0 else { break }

                    startIndex += chunk.consumed
                    let hasMore = startIndex < outgoing.count
                    responseCursor = chunk.cursor

                    let response = HistorySyncResponseEvent(
                        request_id: event.request_id,
                        conversation_id: conversationId,
                        cursor: responseCursor,
                        messages: chunk.chunk,
                        has_more: hasMore
                    )

                    var metadata: Logger.Metadata = [
                        "requestId": .string(event.request_id.uuidString),
                        "conversationId": .string(conversationId.uuidString),
                        "chunkIndex": .stringConvertible(chunkIndex),
                        "chunkSize": .stringConvertible(chunk.chunk.count),
                        "hasMore": .stringConvertible(hasMore),
                        "payloadLimitBytes": .stringConvertible(payloadLimit)
                    ]
                    if let payloadBytes = payloadSizeBytes(response) {
                        metadata["payloadBytes"] = .stringConvertible(payloadBytes)
                    }

                    try await ws.emit(
                        response,
                        logger: logger,
                        metadata: metadata
                    )

                    chunkIndex += 1
                } while startIndex < outgoing.count
            }
        } catch {
            logger.error(
                "Failed to sync history",
                metadata: [
                    "conversationId": .string(conversationId.uuidString),
                    "requestId": .string(event.request_id.uuidString),
                    "error": .string(String(describing: error))
                ]
            )
            await emitError(
                "Failed to sync history",
                ws: ws,
                clientId: nil,
                conversationId: conversationId,
                details: [
                    "conversation_id": conversationId.uuidString,
                    "type": RealtimeEventType.historySyncRequest.rawValue,
                    "request_id": event.request_id.uuidString,
                    "error": String(describing: error)
                ]
            )
        }
    }

    private func handleAttachmentSyncPreflightRequest(
        _ event: AttachmentSyncPreflightRequestEvent,
        ws: WebSocket
    ) async throws {
        let conversationId = event.conversation_id
        do {
            let serverSliceAttachmentIDs = try await serverAttachmentIDsAfterCursor(
                conversationID: conversationId,
                cursor: event.cursor
            )
            let candidateIDs = deduplicatedAttachmentIDs(event.candidate_attachment_ids)
            let candidateSet = Set(candidateIDs)

            let existingSnapshots = try await storage.attachments.snapshots(ids: candidateIDs)
            let attachmentsRootURL = AttachmentFileCleanup.attachmentsRootURL(createIfMissing: false)
            let existingIDSet = Set(
                existingSnapshots.compactMap { snapshot in
                    snapshot.conversationId == conversationId
                        && attachmentBinaryExists(snapshot: snapshot, rootURL: attachmentsRootURL)
                        ? snapshot.id
                        : nil
                }
            )

            let uploadIDs = candidateIDs.filter { existingIDSet.contains($0) == false }
            let downloadIDs = serverSliceAttachmentIDs.filter { candidateSet.contains($0) == false }

            let response = AttachmentSyncPreflightResponseEvent(
                request_id: event.request_id,
                conversation_id: conversationId,
                upload_attachment_ids: uploadIDs,
                download_attachment_ids: downloadIDs
            )
            try await ws.emit(
                response,
                logger: logger,
                metadata: [
                    "requestId": .string(event.request_id.uuidString),
                    "conversationId": .string(conversationId.uuidString),
                    "candidateCount": .stringConvertible(candidateIDs.count),
                    "uploadCount": .stringConvertible(uploadIDs.count),
                    "downloadCount": .stringConvertible(downloadIDs.count)
                ]
            )
        } catch {
            logger.error(
                "Failed attachment sync preflight",
                metadata: [
                    "conversationId": .string(conversationId.uuidString),
                    "requestId": .string(event.request_id.uuidString),
                    "error": .string(String(describing: error))
                ]
            )
            await emitError(
                "Failed to preflight attachments sync",
                ws: ws,
                clientId: nil,
                conversationId: conversationId,
                details: [
                    "conversation_id": conversationId.uuidString,
                    "type": RealtimeEventType.attachmentSyncPreflightRequest.rawValue,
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
            let payloadLimit = event.payload_limit_bytes > 0
                ? event.payload_limit_bytes
                : 0
            let chunker = ConversationListChunker(payloadLimit: payloadLimit)
            let responses = try chunker.chunk(
                requestID: event.request_id,
                conversations: dto
            )
            for (index, response) in responses.enumerated() {
                var metadata: Logger.Metadata = [
                    "requestId": .string(event.request_id.uuidString),
                    "chunkIndex": .stringConvertible(index),
                    "chunkSize": .stringConvertible(response.conversations.count),
                    "hasMore": .stringConvertible(response.has_more),
                    "payloadLimitBytes": .stringConvertible(payloadLimit)
                ]
                if let payloadBytes = payloadSizeBytes(response) {
                    metadata["payloadBytes"] = .stringConvertible(payloadBytes)
                }
                try await ws.emit(
                    response,
                    logger: logger,
                    metadata: metadata
                )
            }
        } catch {
            await emitError(
                "Failed to list conversations",
                ws: ws,
                clientId: nil,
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
        clientId: UUID
    ) async throws {
        do {
            let trimmed = event.title?.trimmingCharacters(in: .whitespacesAndNewlines)
            let normalized = (trimmed?.isEmpty == true) ? nil : trimmed
            guard let _ = try await storage.conversations.snapshot(event.conversation_id) else {
                await emitError(
                    "Conversation not found",
                    ws: ws,
                    clientId: clientId,
                    conversationId: event.conversation_id,
                    details: ["conversation_id": event.conversation_id.uuidString]
                )
                return
            }
            try await localConversationsFacet.edit(event.conversation_id, normalized)
        } catch {
            await emitError(
                "Failed to rename conversation",
                ws: ws,
                clientId: clientId,
                conversationId: event.conversation_id,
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
        clientId: UUID
    ) async throws {
        do {
            let conversationId = event.conversation_id
            try await localConversationsFacet.delete(conversationId)
            let subscribers = await clientHub.subscribers(for: conversationId)
            if subscribers.isEmpty == false {
                for subscriber in subscribers {
                    _ = await clientHub.updateSubscription(clientId: subscriber, conversationId: nil)
                }
            }
        } catch let error as LocalConversationsFacetError {
            switch error {
            case .conversationNotFound:
                await emitError(
                    "Conversation not found",
                    ws: ws,
                    clientId: clientId,
                    conversationId: event.conversation_id,
                    details: ["conversation_id": event.conversation_id.uuidString]
                )
            }
        } catch {
            await emitError(
                "Failed to delete conversation",
                ws: ws,
                clientId: clientId,
                conversationId: event.conversation_id,
                details: [
                    "error": String(describing: error),
                    "conversation_id": event.conversation_id.uuidString,
                    "type": RealtimeEventType.conversationDeleteRequest.rawValue
                ]
            )
        }
    }

    private func handleConversationTitleRegenerate(
        _ event: ConversationTitleRegenerateRequestEvent,
        clientId: UUID
    ) async {
        let result = await localMessageFacet.regenerateTitle(
            event.conversation_id,
            event.force
        )
        switch result {
        case .started:
            return
        case .inFlight:
            await emitTitleRegenerateFailed(
                conversationId: event.conversation_id,
                clientId: clientId,
                code: "in_flight",
                message: "Title generation is already running."
            )
        case .skipped:
            await emitTitleRegenerateFailed(
                conversationId: event.conversation_id,
                clientId: clientId,
                code: "skipped",
                message: "Title generation was skipped."
            )
        }
    }

    private func emitTitleRegenerateFailed(
        conversationId: UUID,
        clientId: UUID,
        code: String,
        message: String
    ) async {
        let failed = ConversationTitleRegenerateFailedEvent(
            conversation_id: conversationId,
            code: code,
            message: message
        )
        if let socket = await socketStore.socket(for: clientId) {
            try? await socket.emit(
                failed,
                logger: logger,
                metadata: [
                    "clientId": .string(clientId.uuidString),
                    "conversationId": .string(conversationId.uuidString)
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

    private func serverAttachmentIDsAfterCursor(
        conversationID: UUID,
        cursor: HistorySyncCursor
    ) async throws -> [UUID] {
        let snapshots = try await storage.messages.historySnapshots(conversationId: conversationID)
        var ordered: [UUID] = []
        var seen: Set<UUID> = []

        for snapshot in snapshots {
            let messageCursor = HistorySyncCursor(
                lastUpdatedAt: snapshot.updatedAt,
                lastMessageID: snapshot.id
            )
            guard messageCursor.isLexicographicallyAfter(cursor) else { continue }
            guard snapshot.isDeleted == false else { continue }
            for attachmentID in snapshot.attachmentIDs {
                guard seen.insert(attachmentID).inserted else { continue }
                ordered.append(attachmentID)
            }
        }

        return ordered
    }

    private func deduplicatedAttachmentIDs(_ ids: [UUID]) -> [UUID] {
        var ordered: [UUID] = []
        ordered.reserveCapacity(ids.count)
        var seen: Set<UUID> = []
        for id in ids {
            guard seen.insert(id).inserted else { continue }
            ordered.append(id)
        }
        return ordered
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

    private func handleConversationSubscribe(_ event: ConversationSubscribeEvent, clientId: UUID, ws: WebSocket) async throws {
        _ = await clientHub.updateSubscription(clientId: clientId, conversationId: event.conversation_id)
        if let conversationId = event.conversation_id {
            let snapshots = try await storage.messages.orderedMessages(conversationId: conversationId)
            if snapshots.isEmpty == false {
                for snapshot in snapshots {
                    let event = ConversationItemAddedEvent(
                        conversation_id: conversationId,
                        message: MessageDTO(snapshot: snapshot)
                    )
                    try await ws.emit(
                        event,
                        logger: logger,
                        metadata: [
                            "conversationId": .string(conversationId.uuidString),
                            "clientId": .string(clientId.uuidString),
                            "source": .string("history_replay")
                        ]
                    )
                }
            }
        }
    }

    @MainActor
    private func handleProbe(_ req: ProviderProbeRequestEvent, ws: WebSocket) async throws {
        guard let capability = Capability(rawValue: req.capability) else {
            await emitError(
                "Unsupported capability",
                ws: ws,
                clientId: nil,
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
                await emitError(
                    "LLM provider not ready",
                    ws: ws,
                    clientId: nil,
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
                await emitError(
                    "Probe failed",
                    ws: ws,
                    clientId: nil,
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
        let models: [LlmModel]
        var warning: String?
        if let state = await fetchConnectedLlmState(), let provider = state.provider {
            let requestID = UUID(uuidString: req.request_id) ?? UUID()
            do {
                let (fetchedModels, fetchedWarning) = try await fetchModelList(for: provider, requestID: requestID)
                models = fetchedModels
                warning = fetchedWarning
            } catch {
                models = []
                warning = String(describing: error)
                logger.warning(
                    "Failed to load provider tags",
                    metadata: [
                        "requestId": .string(req.request_id),
                        "error": .string(warning!)
                    ]
                )
            }
        } else {
            models = []
        }
        let out = ProviderTagsResponseEvent(
            request_id: req.request_id,
            data: models.map { TagInfo(id: $0.id) },
            error: warning
        )
        var metadata: Logger.Metadata = [
            "requestId": .string(req.request_id),
            "modelCount": .stringConvertible(models.count)
        ]
        if let warning {
            metadata["warning"] = .string(warning)
        }
        try await ws.emit(
            out,
            logger: logger,
            metadata: metadata
        )
    }

    @MainActor
    private func validateActiveLlmState(
        clientId: UUID,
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
                clientId: clientId,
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
        clientId: UUID,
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
        await emitError(
            error.errorDescription ?? "LLM session unavailable",
            ws: nil,
            clientId: clientId,
            conversationId: conversationId,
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
        } else {
            guard state.phase != .failed else {
                return .failure(.notReady(state.phase))
            }
        }
        return .success(state)
    }

    private func fetchModelList(
        for provider: ProviderSnapshot,
        requestID: UUID
    ) async throws -> ([LlmModel], String?) {
        try await withCheckedThrowingContinuation { continuation in
            Task {
                do {
                    try await capabilitySessions.withLlmSession { session, state in
                        guard let activeProvider = state.provider else {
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
                        let models = try await session.listModels(
                            LlmModelListRequest(requestID: requestID)
                        )
                        let warning = await session.modelListError(for: requestID)
                        continuation.resume(returning: (models, warning))
                    }
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private func emitError(
        _ message: String,
        ws: WebSocket?,
        clientId: UUID?,
        conversationId: UUID? = nil,
        details: [String: String]
    ) async {
        if let ws {
            await eventEmitter.sendError(
                msg: message,
                ws: ws,
                conversationId: conversationId,
                details: details
            )
            return
        }

        if let clientId,
           let socket = await socketStore.socket(for: clientId)
        {
            await eventEmitter.sendError(
                msg: message,
                ws: socket,
                conversationId: conversationId,
                details: details
            )
            return
        }

        await eventEmitter.sendError(
            msg: message,
            ws: nil,
            conversationId: conversationId,
            details: details
        )
    }

    private func fetchConnectedLlmState() async -> SessionState? {
        guard let state = await capabilitySessions.current(.llm),
              state.phase == .connected else {
            return nil
        }
        return state
    }

    private func payloadSizeBytes<E: RealtimeEvent>(_ event: E) -> Int? {
        do {
            return try encodedEnvelopeSize(event)
        } catch {
            logger.error(
                "Failed to measure realtime payload size",
                metadata: [
                    "event": .string(type(of: event).eventType.rawValue),
                    "error": .string(String(describing: error))
                ]
            )
            return nil
        }
    }

    private func encodedEnvelopeSize<E: RealtimeEvent>(_ event: E) throws -> Int {
        let envelope = try RealtimeEventEnvelope(event)
        let payloadObject = try JSONSerialization.jsonObject(with: envelope.payload)
        let wrapped: [String: Any] = [
            "type": envelope.type.rawValue,
            "payload": payloadObject
        ]
        let encoded = try JSONSerialization.data(withJSONObject: wrapped)
        return encoded.count
    }

    private func observeCapabilityRegistryEvents() async {
        let stream = await capabilitySessionRegistry.events()
        for await event in stream {
            guard Task.isCancelled == false else { break }
            await handleCapabilityRegistryEvent(event)
        }
    }

    private func handleCapabilityRegistryEvent(_ event: CapabilitySessionRegistryEvent) async {
        guard case let .modelLifecycle(payload) = event else { return }
        await broadcastModelLifecycle(payload)
    }

    private func broadcastModelLifecycle(_ payload: ModelLifecycleEvent) async {
        guard
            let action = ProviderModelLifecycleAction(payload.action),
            let status = ProviderModelLifecycleStatus(payload.status)
        else { return }

        let event = ProviderModelLifecycleEvent(
            capability: payload.capability,
            provider_id: payload.provider.id,
            provider_kind: payload.provider.kind,
            model_id: payload.modelID,
            action: action,
            status: status,
            message: payload.message
        )

        await eventEmitter.broadcastToAllConnections(event)
    }
}

private struct ConversationItemsChunk: Sendable {
    var conversationID: UUID
    var items: [ConversationItemsCreateEvent.Item]
    var response: ConversationItemsCreateEvent.ResponseEnvelope?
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

private extension RealtimeRoutes {
    struct InferredImageMetadata: Sendable {
        var mimeType: String?
        var fileExtension: String?
        var width: Int
        var height: Int
    }

    func currentServerPassword() -> String? {
        try? SecretRepo.shared.get(for: serverPasswordRef)
    }

    func bearerToken(from request: Request) -> String? {
        if let bearer = request.headers.bearerAuthorization?.token,
           let normalized = HTTPAuth.normalizeBearer(bearer) {
            return normalized
        }
        if let raw = request.headers.first(name: .authorization),
           let normalized = HTTPAuth.normalizeBearer(raw) {
            return normalized
        }
        return nil
    }

    func timingSafeEquals(_ lhs: String, _ rhs: String) -> Bool {
        let left = Array(lhs.utf8)
        let right = Array(rhs.utf8)
        guard left.count == right.count else { return false }
        var result: UInt8 = 0
        for idx in left.indices {
            result |= left[idx] ^ right[idx]
        }
        return result == 0
    }

    func inferImageMetadata(from bytes: Data) -> InferredImageMetadata {
        guard let source = CGImageSourceCreateWithData(bytes as CFData, nil) else {
            return InferredImageMetadata(
                mimeType: nil,
                fileExtension: nil,
                width: 0,
                height: 0
            )
        }

        let utType = CGImageSourceGetType(source).flatMap { UTType($0 as String) }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let width = properties?[kCGImagePropertyPixelWidth] as? Int ?? 0
        let height = properties?[kCGImagePropertyPixelHeight] as? Int ?? 0

        return InferredImageMetadata(
            mimeType: utType?.preferredMIMEType,
            fileExtension: utType?.preferredFilenameExtension,
            width: width,
            height: height
        )
    }

    func normalizedMIMEType(preferred: String?, fallback: String?) -> String {
        let normalizedPreferred = preferred?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        if let normalizedPreferred, normalizedPreferred.isEmpty == false {
            return normalizedPreferred
        }
        let normalizedFallback = fallback?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        if let normalizedFallback, normalizedFallback.isEmpty == false {
            return normalizedFallback
        }
        return "application/octet-stream"
    }

    func preferredExtension(mimeType: String, fallback: String?) -> String {
        if let fallback, fallback.isEmpty == false {
            return fallback
        }
        switch mimeType {
        case "image/jpeg":
            return "jpg"
        case "image/png":
            return "png"
        case "image/webp":
            return "webp"
        case "image/heic":
            return "heic"
        default:
            return "bin"
        }
    }

    func attachmentBinaryExists(snapshot: AttachmentSnapshot, rootURL: URL?) -> Bool {
        guard let rootURL else { return false }
        let relativePath = snapshot.originalRelativePath
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard relativePath.isEmpty == false else { return false }
        let fileURL = rootURL.appendingPathComponent(relativePath, isDirectory: false)
        return FileManager.default.fileExists(atPath: fileURL.path)
            && FileManager.default.isReadableFile(atPath: fileURL.path)
    }

    func ensureParentDirectory(for fileURL: URL) throws {
        let directoryURL = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: directoryURL,
            withIntermediateDirectories: true
        )
    }

    func promoteUploadedFile(tempURL: URL, finalURL: URL) throws {
        if FileManager.default.fileExists(atPath: finalURL.path) {
            _ = try FileManager.default.replaceItemAt(
                finalURL,
                withItemAt: tempURL,
                backupItemName: nil,
                options: [.usingNewMetadataOnly]
            )
            return
        }
        try FileManager.default.moveItem(at: tempURL, to: finalURL)
    }

    func sha256Hex(_ bytes: Data) -> String {
        SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }
}
