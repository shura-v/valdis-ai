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
        let payloadLimitBytes = resolvedPayloadLimit(for: provider)

        do {
            let response = try await withTaskCancellationHandler {
                try await self.requestSyncResponse(
                    conversationID: conversationID,
                    cursor: cursor,
                    transport: transport,
                    payloadLimitBytes: payloadLimitBytes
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

        do {
            let pending = try await tempHistory.pendingMessages(conversationID)
            let pendingIDs = Set(pending.map(\.id))
            let acknowledgedIDs = response.messages.compactMap { message -> UUID? in
                pendingIDs.contains(message.id) ? message.id : nil
            }
            if acknowledgedIDs.isEmpty == false {
                try await tempHistory.markMessagesAcknowledged(acknowledgedIDs)
            }
        } catch {
            var metadata = providerMetadata(conversationID: conversationID, provider: provider)
            metadata["error"] = .string(String(describing: error))
            logger.error("history_sync_ack_mark_failed", metadata: metadata)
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
            return HistorySyncError(
                message: "Connection unavailable",
                details: ["reason": "connection_unavailable"]
            )
        case let .requestFailed(message, details):
            return HistorySyncError(message: message, details: details)
        case .unexpectedAcknowledgement:
            return HistorySyncError(message: "Unexpected acknowledgement")
        }
    }

    func requestSyncResponse(
        conversationID: UUID,
        cursor: HistorySyncCursor,
        transport: any TransportConnection,
        payloadLimitBytes: Int
    ) async throws -> HistorySyncResponseEvent {
        if let existing = inflightSyncTasks[conversationID] {
            return try await existing.value
        }

        let conversations = conversations
        let sessionPolicy = sessionPolicy
        let uuid = uuid
        let logger = logger
        let actor = self

        let task = Task<HistorySyncResponseEvent, Swift.Error> {
            try await HistoryClientActor.executeSync(
                conversationID: conversationID,
                cursor: cursor,
                transport: transport,
                conversations: conversations,
                messages: messages,
                payloadLimitBytes: payloadLimitBytes,
                sessionPolicy: sessionPolicy,
                uuid: uuid,
                logger: logger,
                onDisconnect: {
                    await actor.blockConversation(conversationID)
                }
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
        cursor: HistorySyncCursor,
        transport: any TransportConnection,
        conversations: StorageConversationsClient,
        messages: MessagesClient,
        payloadLimitBytes: Int,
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

        let durableMessages = try await messages.orderedMessages(conversationID)
        let filteredMessages = durableMessages.filter { message in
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

        var aggregatedCursor = cursor
        var aggregatedMessages: [MessageSnapshot] = []
        var pendingIndex = filteredMessages.startIndex
        var chunkIndex = 0
        var finalResponseID = IdGenerator.null
        var shouldRequestAdditionalChunks = false

        let chunker = MessageChunker(payloadLimit: payloadLimitBytes)
        repeat {
            let chunkConversation = chunkIndex == 0 ? conversationSnapshot : nil
            let chunk = try chunker.chunk(
                conversationID: conversationID,
                cursor: aggregatedCursor,
                messages: filteredMessages,
                startIndex: pendingIndex,
                conversationSnapshot: chunkConversation
            )
            pendingIndex += chunk.consumed

            let requestID = uuid.next()
            let request = HistorySyncRequestEvent(
                request_id: requestID,
                conversation_id: conversationID,
                cursor: aggregatedCursor,
                messages: chunk.chunk,
                conversation: chunkConversation,
                payload_limit_bytes: payloadLimitBytes
            )

            let response = try await dispatchHistorySyncRequest(
                request: request,
                requestID: requestID,
                transport: transport,
                timeout: sessionPolicy.requestTimeout,
                onDisconnect: onDisconnect
            )

            aggregatedCursor = response.cursor
            aggregatedMessages.append(contentsOf: response.messages)
            finalResponseID = response.request_id
            chunkIndex += 1
            shouldRequestAdditionalChunks = response.messages.isEmpty == false
        } while pendingIndex < filteredMessages.count || shouldRequestAdditionalChunks

        return HistorySyncResponseEvent(
            request_id: finalResponseID,
            conversation_id: conversationID,
            cursor: aggregatedCursor,
            messages: aggregatedMessages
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
            var aggregatedMessages: [MessageSnapshot] = []
            var latestCursor = request.cursor
            var latestConversationID = request.conversation_id
            for await event in transport.events() {
                switch event {
                case .message(let inbound):
                    if inbound.type == .historySyncResponse,
                       let response = inbound.decode(HistorySyncResponseEvent.self),
                       response.request_id == requestID {
                        aggregatedMessages.append(contentsOf: response.messages)
                        latestCursor = response.cursor
                        latestConversationID = response.conversation_id
                        if response.has_more {
                            continue
                        }
                        return HistorySyncResponseEvent(
                            request_id: response.request_id,
                            conversation_id: latestConversationID,
                            cursor: latestCursor,
                            messages: aggregatedMessages
                        )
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

    private static func chunkMessages(
        conversationID: UUID,
        cursor: HistorySyncCursor,
        messages: [MessageSnapshot],
        startIndex: Int,
        conversationSnapshot: ConversationSnapshot?,
        payloadLimit: Int
    ) throws -> (chunk: [MessageSnapshot], consumed: Int) {
        guard startIndex < messages.count else {
            return ([], 0)
        }

        var chunk: [MessageSnapshot] = []
        var consumed = 0
        var index = startIndex

        while index < messages.count {
            let candidate = messages[index]
            chunk.append(candidate)
            if payloadLimit > 0 {
                let fits = try chunkFitsLimit(
                    conversationID: conversationID,
                    cursor: cursor,
                    messages: chunk,
                    conversationSnapshot: conversationSnapshot,
                    payloadLimit: payloadLimit
                )
                if fits {
                    consumed += 1
                    index += 1
                    continue
                }
                chunk.removeLast()
                if chunk.isEmpty {
                    chunk = [candidate]
                    consumed = 1
                    index += 1
                }
                break
            } else {
                consumed += 1
                index += 1
            }
        }

        if chunk.isEmpty, startIndex < messages.count {
            chunk = [messages[startIndex]]
            consumed = 1
        }

        return (chunk, consumed)
    }

    private static func chunkFitsLimit(
        conversationID: UUID,
        cursor: HistorySyncCursor,
        messages: [MessageSnapshot],
        conversationSnapshot: ConversationSnapshot?,
        payloadLimit: Int
    ) throws -> Bool {
        guard payloadLimit > 0 else { return true }
        let request = HistorySyncRequestEvent(
            request_id: IdGenerator.null,
            conversation_id: conversationID,
            cursor: cursor,
            messages: messages,
            conversation: conversationSnapshot,
            payload_limit_bytes: payloadLimit
        )
        let encodedSize = try encodedSize(of: request)
        return encodedSize <= payloadLimit
    }

    private static func encodedSize(of request: HistorySyncRequestEvent) throws -> Int {
        let envelope = try RealtimeEventEnvelope(request)
        let payloadObject = try JSONSerialization.jsonObject(with: envelope.payload)
        let object: [String: Any] = [
            "type": envelope.type.rawValue,
            "payload": payloadObject
        ]
        let data = try JSONSerialization.data(withJSONObject: object)
        return data.count
    }

    func setConversationPhase(_ conversationID: UUID, _ phase: ConversationPipelineState.Phase) async {
        var state = await ensureConversationState(conversationID)
        state.phase = phase
        conversationStates[conversationID] = state
    }

    func finalizeSync(conversationID: UUID, status: HistorySyncStatus) async {
        if blockedConversations.contains(conversationID) {
            await setConversationPhase(conversationID, .blocked)
            return
        }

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

    func resolvedPayloadLimit(for provider: ProviderSnapshot?) -> Int {
        provider?.resolvedRealtimePayloadLimitBytes ?? sessionPolicy.realtimePayloadLimitBytes
    }

}

extension HistoryClientActor {
    func blockConversation(_ conversationID: UUID) async {
        let (inserted, _) = blockedConversations.insert(conversationID)
        guard inserted else { return }
        await setConversationPhase(conversationID, .blocked)
        logger.warning(
            "history_sync_conversation_blocked",
            metadata: baseMetadata(conversationID: conversationID)
        )
    }

    func unblockBlockedConversations() async {
        guard blockedConversations.isEmpty == false else { return }
        let blocked = blockedConversations
        blockedConversations.removeAll()
        for conversationID in blocked {
            await setConversationPhase(conversationID, .waitingForSession)
        }
        logger.info("history_sync_conversations_unblocked")
    }
}
