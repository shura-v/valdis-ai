import Foundation
import Logging

extension HistoryClientActor {
    func resolveActiveHistoryState(conversationID: UUID) async -> SessionState? {
        guard Task.isCancelled == false else { return nil }

        startObservationIfNeeded()
        await awaitFirstSessionObservation()
        let state = latestSessionState

        guard let state else {
            logger.debug(
                "history_sync_skipped_missing_state",
                metadata: baseMetadata(conversationID: conversationID)
            )
            await clearFingerprintIfNeeded(reason: "missing_state", conversationID: conversationID)
            return nil
        }

        if state.phase == .noop {
            logger.debug(
                "history_sync_skipped_phase_noop",
                metadata: baseMetadata(conversationID: conversationID)
            )
            await clearFingerprintIfNeeded(reason: "phase_noop", conversationID: conversationID)
            return nil
        }

        guard state.phase == .connected else {
            var metadata = providerMetadata(conversationID: conversationID, provider: state.provider)
            metadata["phase"] = .string(state.phase.rawValue)
            logger.debug("history_sync_skipped_unready_session", metadata: metadata)
            return nil
        }

        return state
    }

    func ensureFingerprint(for provider: ProviderSnapshot?, conversationID: UUID) async {
        guard let provider else {
            await clearFingerprintIfNeeded(reason: "missing_provider", conversationID: conversationID)
            return
        }
        guard Task.isCancelled == false else { return }
        let fingerprint = ProviderFingerprint(snapshot: provider)
        if let current = lastProviderSnapshot {
            let isSameProvider = current.id == provider.id
            let isSameEndpoint = lastProviderFingerprint == fingerprint
            guard isSameProvider && isSameEndpoint else {
                do {
                    try await historyState.resetState()
                    logger.info(
                        "history_sync_cursor_reset",
                        metadata: providerMetadata(conversationID: conversationID, provider: provider)
                    )
                    await resetConversationState(conversationID)
                } catch {
                    var metadata = providerMetadata(conversationID: conversationID, provider: provider)
                    metadata["error"] = .string(String(describing: error))
                    logger.error("history_sync_cursor_reset_failed", metadata: metadata)
                }
                lastProviderSnapshot = provider
                lastProviderFingerprint = fingerprint
                return
            }
            lastProviderSnapshot = provider
            lastProviderFingerprint = fingerprint
        } else {
            lastProviderSnapshot = provider
            lastProviderFingerprint = fingerprint
        }
    }

    func clearFingerprintIfNeeded(reason: String, conversationID: UUID) async {
        guard Task.isCancelled == false else { return }
        guard lastProviderSnapshot != nil else { return }
        lastProviderSnapshot = nil
        lastProviderFingerprint = nil
        do {
            try await historyState.resetState()
            var metadata = baseMetadata(conversationID: conversationID)
            metadata["reason"] = .string(reason)
            logger.info("history_sync_cursor_cleared", metadata: metadata)
        } catch {
            var metadata = baseMetadata(conversationID: conversationID)
            metadata["reason"] = .string(reason)
            metadata["error"] = .string(String(describing: error))
            logger.error("history_sync_cursor_clear_failed", metadata: metadata)
        }
        await resetAllConversationStates()
    }

    enum HistoryTransportResolution {
        case ready(any TransportConnection)
        case noop
        case pending
        case skipped
    }

    func waitForHistoryTransport(
        conversationID: UUID,
        provider: ProviderSnapshot?
    ) async -> HistoryTransportResolution {
        var attempt = 0

        while true {
            if Task.isCancelled {
                return .skipped
            }
            let resolution = await resolveHistorySession(
                conversationID: conversationID,
                provider: provider
            )
            switch resolution {
            case .ready:
                if attempt > 0 {
                    var metadata = providerMetadata(conversationID: conversationID, provider: provider)
                    metadata["attempts"] = .string("\(attempt)")
                    logger.info("history_transport_ready_after_wait", metadata: metadata)
                }
                return resolution
            case .noop:
                return .noop
            case .pending:
                attempt += 1
                if attempt == 1 {
                    var metadata = providerMetadata(conversationID: conversationID, provider: provider)
                    metadata["reason"] = .string("transport_unavailable")
                    logger.debug("history_transport_waiting_for_connection", metadata: metadata)
                }

                do {
                    try await Task.sleep(for: .milliseconds(100))
                } catch is CancellationError {
                    return .skipped
                } catch {
                    return .pending
                }
            case .skipped:
                return .skipped
            }
        }
    }

    private func resolveHistorySession(
        conversationID: UUID,
        provider: ProviderSnapshot?
    ) async -> HistoryTransportResolution {
        guard let session = await capabilitySessions.historySessionSnapshot() else {
            return .pending
        }

        if session.mode == .noop {
            return .noop
        }

        guard let transport = session.transport else {
            return .pending
        }

        return .ready(transport)
    }

    func performSync(
        conversationID: UUID,
        provider: ProviderSnapshot?,
        transport: any TransportConnection
    ) async -> HistorySyncStatus {
        guard Task.isCancelled == false else { return .skipped }

        let cursor = await historyState.loadCursor(for: conversationID)

        do {
            let response = try await withTaskCancellationHandler {
                try await self.requestSyncResponse(
                    conversationID: conversationID,
                    provider: provider,
                    cursor: cursor,
                    transport: transport
                )
            } onCancel: {
                Task { await self.cancelSync(conversationID: conversationID) }
            }

            await applyResponse(
                response: response,
                conversationID: conversationID,
                provider: provider
            )
            return .success
        } catch is CancellationError {
            var metadata = providerMetadata(conversationID: conversationID, provider: provider)
            metadata["reason"] = .string("History sync cancelled")
            logger.debug("history_sync_cancelled", metadata: metadata)
            return .skipped
        } catch let error as SyncError {
            let historyError = historySyncError(from: error)
            logDispatchError(
                error,
                conversationID: conversationID,
                provider: provider
            )
            return .failed(historyError)
        } catch {
            let historyError = HistorySyncError(
                message: "History sync failed",
                details: ["error": String(describing: error)]
            )
            var metadata = providerMetadata(conversationID: conversationID, provider: provider)
            metadata["error"] = .string(String(describing: error))
            logger.error("history_sync_failed", metadata: metadata)
            return .failed(historyError)
        }
    }

    func cancelSync(conversationID: UUID) {
        if let task = inflightSyncTasks.removeValue(forKey: conversationID) {
            task.cancel()
        }
    }

    func apply(
        response: HistorySyncResponseEvent,
        conversationID: UUID,
        provider: ProviderSnapshot?
    ) async {
        guard Task.isCancelled == false else { return }

        await applyResponse(
            response: response,
            conversationID: conversationID,
            provider: provider
        )
    }

    func applyResponse(
        response: HistorySyncResponseEvent,
        conversationID: UUID,
        provider: ProviderSnapshot?
    ) async {
        guard Task.isCancelled == false else { return }

        var latestActivity: Date?

        for message in response.messages {
            guard Task.isCancelled == false else { return }
            do {
                try await messages.upsert(message)
                if let current = latestActivity {
                    if message.updatedAt > current {
                        latestActivity = message.updatedAt
                    }
                } else {
                    latestActivity = message.updatedAt
                }
            } catch {
                var metadata = providerMetadata(conversationID: conversationID, provider: provider)
                metadata["message_id"] = .string(message.id.uuidString.lowercased())
                metadata["error"] = .string(String(describing: error))
                logger.error("history_sync_message_upsert_failed", metadata: metadata)
            }
        }

        if let latestActivity {
            do {
                try await conversations.markActivity(conversationID, latestActivity)
            } catch {
                var metadata = providerMetadata(conversationID: conversationID, provider: provider)
                metadata["error"] = .string(String(describing: error))
                logger.error("history_sync_mark_activity_failed", metadata: metadata)
            }
        }

        do {
            try await historyState.saveCursor(response.cursor, for: conversationID)
        } catch {
            var metadata = providerMetadata(conversationID: conversationID, provider: provider)
            metadata["error"] = .string(String(describing: error))
            logger.error("history_sync_save_cursor_failed", metadata: metadata)
            return
        }

        var completionMetadata = providerMetadata(conversationID: conversationID, provider: provider)
        completionMetadata["messages"] = .stringConvertible(response.messages.count)
        logger.info("history_sync_completed", metadata: completionMetadata)
    }

    func logDispatchError(
        _ error: SyncError,
        conversationID: UUID,
        provider: ProviderSnapshot?
    ) {
        var metadata = providerMetadata(conversationID: conversationID, provider: provider)
        switch error {
        case .connectionUnavailable:
            metadata["reason"] = .string("connection_unavailable")
            logger.warning("history_sync_skipped_connection_unavailable", metadata: metadata)
        case let .requestFailed(message, details):
            metadata["reason"] = .string("request_failed")
            metadata["message"] = .string(message)
            if details.isEmpty == false {
                metadata["details"] = .string(details.description)
            }
            logger.error("history_sync_request_failed", metadata: metadata)
        case .unexpectedAcknowledgement:
            metadata["reason"] = .string("unexpected_ack")
            logger.error("history_sync_unexpected_ack", metadata: metadata)
        }
    }

    func historySyncError(from error: SyncError) -> HistorySyncError {
        switch error {
        case .connectionUnavailable:
            return HistorySyncError(message: "Connection unavailable")
        case let .requestFailed(message, details):
            return HistorySyncError(message: message, details: details)
        case .unexpectedAcknowledgement:
            return HistorySyncError(message: "Unexpected acknowledgement")
        }
    }

    func requestSyncResponse(
        conversationID: UUID,
        provider: ProviderSnapshot?,
        cursor: HistorySyncCursor,
        transport: any TransportConnection
    ) async throws -> HistorySyncResponseEvent {
        if let existing = inflightSyncTasks[conversationID] {
            return try await existing.value
        }

        let conversations = conversations
        let messages = messages
        let attachmentBinaryResolver = attachmentBinaryResolver
        let attachmentUploadClient = attachmentUploadClient
        let attachmentDownloadClient = attachmentDownloadClient
        let sessionPolicy = sessionPolicy
        let uuid = uuid
        let logger = logger
        let task = Task<HistorySyncResponseEvent, Swift.Error> {
            try await HistoryClientActor.executeSync(
                conversationID: conversationID,
                provider: provider,
                cursor: cursor,
                transport: transport,
                conversations: conversations,
                messages: messages,
                attachmentBinaryResolver: attachmentBinaryResolver,
                attachmentUploadClient: attachmentUploadClient,
                attachmentDownloadClient: attachmentDownloadClient,
                sessionPolicy: sessionPolicy,
                uuid: uuid,
                logger: logger,
                onDisconnect: {}
            )
        }
        inflightSyncTasks[conversationID] = task

        do {
            let result = try await task.value
            inflightSyncTasks.removeValue(forKey: conversationID)
            return result
        } catch {
            inflightSyncTasks.removeValue(forKey: conversationID)
            throw error
        }
    }

    static func executeSync(
        conversationID: UUID,
        provider: ProviderSnapshot?,
        cursor: HistorySyncCursor,
        transport: any TransportConnection,
        conversations: StorageConversationsClient,
        messages: MessagesClient,
        attachmentBinaryResolver: AttachmentBinaryResolver,
        attachmentUploadClient: AttachmentUploadClient,
        attachmentDownloadClient: AttachmentDownloadClient,
        sessionPolicy: SessionPolicy,
        uuid: IdGenerator,
        logger: Logger,
        onDisconnect: @escaping @Sendable () async -> Void
    ) async throws -> HistorySyncResponseEvent {
        let conversationSnapshot: ConversationSnapshot?
        do {
            conversationSnapshot = try await conversations.snapshot(conversationID)
        } catch {
            conversationSnapshot = nil
        }

        let durableSnapshots = try await messages.historySnapshots(conversationID)
        let filteredMessages = durableSnapshots.filter { message in
            let messageCursor = HistorySyncCursor(
                lastUpdatedAt: message.updatedAt,
                lastMessageID: message.id
            )
            return messageCursor.isLexicographicallyAfter(cursor)
        }

        let metadata: Logger.Metadata = [
            "conversation_id": .string(conversationID.uuidString.lowercased()),
            "outgoing_message_count": .stringConvertible(filteredMessages.count)
        ]
        logger.info("history_sync_outbound_messages", metadata: metadata)

        let candidateAttachmentIDs = candidateAttachmentIDs(from: filteredMessages)
        let preflightRequestID = UUID()

        let preflightResponse = try await dispatchAttachmentSyncPreflightRequest(
            request: AttachmentSyncPreflightRequestEvent(
                request_id: preflightRequestID,
                conversation_id: conversationID,
                cursor: cursor,
                candidate_attachment_ids: candidateAttachmentIDs
            ),
            requestID: preflightRequestID,
            transport: transport,
            timeout: sessionPolicy.requestTimeout,
            onDisconnect: onDisconnect
        )
        logger.info(
            "attachment_sync_preflight_completed",
            metadata: [
                "conversation_id": .string(conversationID.uuidString.lowercased()),
                "candidate_attachment_count": .stringConvertible(candidateAttachmentIDs.count),
                "upload_attachment_count": .stringConvertible(preflightResponse.upload_attachment_ids.count),
                "download_attachment_count": .stringConvertible(preflightResponse.download_attachment_ids.count)
            ]
        )

        if let provider,
           preflightResponse.upload_attachment_ids.isEmpty == false {
            logger.info(
                "attachment_sync_upload_started",
                metadata: [
                    "conversation_id": .string(conversationID.uuidString.lowercased()),
                    "upload_attachment_count": .stringConvertible(preflightResponse.upload_attachment_ids.count)
                ]
            )

            do {
                let uploads = try await attachmentBinaryResolver.resolve(preflightResponse.upload_attachment_ids)
                for attachment in uploads {
                    let ackID = try await attachmentUploadClient.upload(
                        provider,
                        conversationID,
                        attachment
                    )
                    guard ackID == attachment.id else {
                        throw SyncError.unexpectedAcknowledgement
                    }
                }

                logger.info(
                    "attachment_sync_upload_completed",
                    metadata: [
                        "conversation_id": .string(conversationID.uuidString.lowercased()),
                        "upload_attachment_count": .stringConvertible(uploads.count)
                    ]
                )
            } catch let error as SyncError {
                throw error
            } catch {
                throw SyncError.requestFailed(
                    message: "Failed to upload attachment payload",
                    details: ["error": String(describing: error)]
                )
            }
        }

        if let provider,
           preflightResponse.download_attachment_ids.isEmpty == false {
            logger.info(
                "attachment_sync_download_started",
                metadata: [
                    "conversation_id": .string(conversationID.uuidString.lowercased()),
                    "download_attachment_count": .stringConvertible(preflightResponse.download_attachment_ids.count)
                ]
            )

            do {
                for attachmentID in preflightResponse.download_attachment_ids {
                    let ackID = try await attachmentDownloadClient.download(
                        provider,
                        conversationID,
                        attachmentID
                    )
                    guard ackID == attachmentID else {
                        throw SyncError.unexpectedAcknowledgement
                    }
                }

                logger.info(
                    "attachment_sync_download_completed",
                    metadata: [
                        "conversation_id": .string(conversationID.uuidString.lowercased()),
                        "download_attachment_count": .stringConvertible(preflightResponse.download_attachment_ids.count)
                    ]
                )
            } catch let error as SyncError {
                throw error
            } catch {
                throw SyncError.requestFailed(
                    message: "Failed to download attachment payload",
                    details: ["error": String(describing: error)]
                )
            }
        }

        let requestID = UUID()

        let request = HistorySyncRequestEvent(
            request_id: requestID,
            conversation_id: conversationID,
            cursor: cursor,
            messages: filteredMessages,
            conversation: conversationSnapshot
        )

        return try await dispatchHistorySyncRequest(
            request: request,
            requestID: requestID,
            transport: transport,
            timeout: sessionPolicy.requestTimeout,
            onDisconnect: onDisconnect
        )
    }

    private static func dispatchHistorySyncRequest(
        request: HistorySyncRequestEvent,
        requestID: UUID,
        transport: any TransportConnection,
        timeout: Duration,
        onDisconnect: @escaping @Sendable () async -> Void
    ) async throws -> HistorySyncResponseEvent {
        let envelope = try RealtimeEventEnvelope(request)
        let command = TransportCommand(id: requestID, payload: .realtime(envelope))

        let responseTask = Task<HistorySyncResponseEvent, Swift.Error> {
            for await event in transport.events() {
                switch event {
                case .message(let inbound):
                    if inbound.type == .historySyncResponse,
                       let response = inbound.decode(HistorySyncResponseEvent.self),
                       response.request_id == requestID {
                        return response
                    }
                    if inbound.type == .error,
                       let error = inbound.decode(ErrorEvent.self) {
                        let matches = error.error.details["request_id"]?
                            .caseInsensitiveCompare(requestID.uuidString) == .orderedSame
                        if matches {
                            throw SyncError.requestFailed(
                                message: error.error.message,
                                details: error.error.details
                            )
                        }
                    }
                case .failure(let failure):
                    throw SyncError.requestFailed(
                        message: failure.error.message,
                        details: failure.error.details
                    )
                case .disconnected:
                    await onDisconnect()
                    throw SyncError.connectionUnavailable
                case .connected:
                    continue
                }
            }
            throw SyncError.connectionUnavailable
        }

        do {
            try await transport.send(command)
        } catch {
            responseTask.cancel()
            throw error
        }

        do {
            return try await withThrowingTaskGroup(of: HistorySyncResponseEvent.self) { group in
                group.addTask { try await responseTask.value }
                group.addTask {
                    try await Task.sleep(for: timeout)
                    throw SyncError.connectionUnavailable
                }
                defer { group.cancelAll() }
                guard let result = try await group.next() else {
                    throw SyncError.connectionUnavailable
                }
                return result
            }
        } catch {
            responseTask.cancel()
            throw error
        }
    }

    private static func dispatchAttachmentSyncPreflightRequest(
        request: AttachmentSyncPreflightRequestEvent,
        requestID: UUID,
        transport: any TransportConnection,
        timeout: Duration,
        onDisconnect: @escaping @Sendable () async -> Void
    ) async throws -> AttachmentSyncPreflightResponseEvent {
        let envelope = try RealtimeEventEnvelope(request)
        let command = TransportCommand(id: requestID, payload: .realtime(envelope))

        let responseTask = Task<AttachmentSyncPreflightResponseEvent, Swift.Error> {
            for await event in transport.events() {
                switch event {
                case .message(let inbound):
                    if inbound.type == .attachmentSyncPreflightResponse,
                       let response = inbound.decode(AttachmentSyncPreflightResponseEvent.self),
                       response.request_id == requestID {
                        return response
                    }
                    if inbound.type == .error,
                       let error = inbound.decode(ErrorEvent.self) {
                        let matches = error.error.details["request_id"]?
                            .caseInsensitiveCompare(requestID.uuidString) == .orderedSame
                        if matches {
                            throw SyncError.requestFailed(
                                message: error.error.message,
                                details: error.error.details
                            )
                        }
                    }
                case .failure(let failure):
                    throw SyncError.requestFailed(
                        message: failure.error.message,
                        details: failure.error.details
                    )
                case .disconnected:
                    await onDisconnect()
                    throw SyncError.connectionUnavailable
                case .connected:
                    continue
                }
            }
            throw SyncError.connectionUnavailable
        }

        do {
            try await transport.send(command)
        } catch {
            responseTask.cancel()
            throw error
        }

        do {
            return try await withThrowingTaskGroup(of: AttachmentSyncPreflightResponseEvent.self) { group in
                group.addTask { try await responseTask.value }
                group.addTask {
                    try await Task.sleep(for: timeout)
                    throw SyncError.connectionUnavailable
                }
                defer { group.cancelAll() }
                guard let result = try await group.next() else {
                    throw SyncError.connectionUnavailable
                }
                return result
            }
        } catch {
            responseTask.cancel()
            throw error
        }
    }

    private static func candidateAttachmentIDs(from messages: [MessageSnapshot]) -> [UUID] {
        var ordered: [UUID] = []
        ordered.reserveCapacity(messages.count)
        var seen: Set<UUID> = []

        for message in messages {
            guard message.isDeleted == false else { continue }
            for attachmentID in message.attachmentIDs {
                guard seen.insert(attachmentID).inserted else { continue }
                ordered.append(attachmentID)
            }
        }

        return ordered
    }

    func setConversationPhase(_ conversationID: UUID, _ phase: ConversationPipelineState.Phase) async {
        var state = await ensureConversationState(conversationID)
        state.phase = phase
        conversationStates[conversationID] = state
    }

    func finalizeSync(conversationID: UUID, status: HistorySyncStatus) async {
        switch status {
        case .success:
            await updateInitialSyncCompleted(conversationID, completed: true)
            await setConversationPhase(conversationID, .idle)
        case let .failed(error):
            await setConversationPhase(conversationID, .failed(error))
        case .skipped:
            let conversation = await ensureConversationState(conversationID)
            await setConversationPhase(conversationID, conversation.hasCompletedInitialSync ? .idle : .waitingForSession)
        }
    }

    func updateInitialSyncCompleted(_ conversationID: UUID, completed: Bool) async {
        var state = await ensureConversationState(conversationID)
        guard state.hasCompletedInitialSync != completed else {
            conversationStates[conversationID] = state
            return
        }
        state.hasCompletedInitialSync = completed
        conversationStates[conversationID] = state
        do {
            if completed {
                try await historyState.markInitialSyncCompleted(for: conversationID)
            } else {
                try await historyState.clearInitialSyncState(for: conversationID)
            }
        } catch {
            var metadata = baseMetadata(conversationID: conversationID)
            metadata["error"] = .string(String(describing: error))
            metadata["flag"] = .string(completed ? "completed" : "cleared")
            logger.error("history_initial_sync_flag_update_failed", metadata: metadata)
        }
    }

    func ensureConversationState(_ conversationID: UUID) async -> ConversationPipelineState {
        if let existing = conversationStates[conversationID] {
            return existing
        }
        let persisted = await historyState.hasCompletedInitialSync(for: conversationID)
        var state = ConversationPipelineState()
        state.hasCompletedInitialSync = persisted
        conversationStates[conversationID] = state
        return state
    }

    func resetConversationState(_ conversationID: UUID) async {
        conversationStates[conversationID] = ConversationPipelineState()
        do {
            try await historyState.clearInitialSyncState(for: conversationID)
        } catch {
            var metadata = baseMetadata(conversationID: conversationID)
            metadata["error"] = .string(String(describing: error))
            logger.error("history_initial_sync_flag_clear_failed", metadata: metadata)
        }
    }

    func resetAllConversationStates() async {
        conversationStates.removeAll()
    }

    func state(for conversationID: UUID) async -> HistoryConversationPipelineState {
        startObservationIfNeeded()
        let conversation = await ensureConversationState(conversationID)
        let sessionPhase = latestSessionState?.phase ?? .idle
        let hasActiveSession = (latestSessionState?.provider != nil)
        return HistoryConversationPipelineState(
            phase: conversation.phase.asPublicPhase,
            hasCompletedInitialSync: conversation.hasCompletedInitialSync,
            sessionPhase: sessionPhase,
            hasActiveSession: hasActiveSession
        )
    }

    nonisolated func baseMetadata(conversationID: UUID) -> Logger.Metadata {
        [
            "conversation_id": .string(conversationID.uuidString.lowercased())
        ]
    }

    nonisolated func providerMetadata(
        conversationID: UUID,
        provider: ProviderSnapshot?
    ) -> Logger.Metadata {
        var metadata = baseMetadata(conversationID: conversationID)
        if let provider {
            metadata["provider_id"] = .string(provider.id.uuidString.lowercased())
            metadata["base_url"] = .string(provider.baseURL)
        }
        return metadata
    }

}
