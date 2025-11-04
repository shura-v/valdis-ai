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

    func performSync(conversationID: UUID, provider: ProviderSnapshot?) async -> HistorySyncStatus {
        guard Task.isCancelled == false else { return .skipped }

        let cursor = await historyState.loadCursor(for: conversationID)

        do {
            let response = try await withTaskCancellationHandler {
                try await self.requestSyncResponse(
                    conversationID: conversationID,
                    cursor: cursor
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
            metadata["reason"] = .string("cancelled")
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
            return HistorySyncError(message: "Connection unavailable")
        case let .requestFailed(message, details):
            return HistorySyncError(message: message, details: details)
        case .unexpectedAcknowledgement:
            return HistorySyncError(message: "Unexpected acknowledgement")
        }
    }

    func requestSyncResponse(
        conversationID: UUID,
        cursor: HistorySyncCursor
    ) async throws -> HistorySyncResponseEvent {
        if let existing = inflightSyncTasks[conversationID] {
            return try await existing.value
        }

        let realtime = realtime
        let conversations = conversations
        let sessionPolicy = sessionPolicy
        let uuid = uuid

        let task = Task<HistorySyncResponseEvent, Swift.Error> {
            try await HistoryClientActor.executeSync(
                conversationID: conversationID,
                cursor: cursor,
                realtime: realtime,
                conversations: conversations,
                messages: messages,
                sessionPolicy: sessionPolicy,
                uuid: uuid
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
        realtime: ChatRealtimeClient,
        conversations: StorageConversationsClient,
        messages: MessagesClient,
        sessionPolicy: SessionPolicy,
        uuid: IdGenerator
    ) async throws -> HistorySyncResponseEvent {
        let isConnected = await MainActor.run {
            realtime.connectionState() == .connected
        }

        if isConnected == false {
            let connected = await realtime.waitUntilConnected(sessionPolicy.requestTimeout.historyTimeInterval)
            guard connected else {
                throw SyncError.connectionUnavailable
            }
        }

        let requestID = uuid.next()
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

        let request = HistorySyncRequestEvent(
            request_id: requestID,
            conversation_id: conversationID,
            cursor: cursor,
            messages: filteredMessages,
            conversation: conversationSnapshot
        )

        let responseEvent = try await realtime.emitWithAck(
            request,
            sessionPolicy.requestTimeout.historyTimeInterval,
            { event in
                if let response = event as? HistorySyncResponseEvent {
                    return response.request_id == requestID
                }
                if let error = event as? ErrorEvent {
                    return error.error.details["request_id"]?.caseInsensitiveCompare(requestID.uuidString) == .orderedSame
                }
                return false
            },
            { event in
                guard let error = event as? ErrorEvent else { return nil }
                return SyncError.requestFailed(message: error.error.message, details: error.error.details)
            }
        )

        guard let response = responseEvent as? HistorySyncResponseEvent else {
            throw SyncError.unexpectedAcknowledgement
        }

        return response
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
        if completed {
            replayEligibleConversations.insert(conversationID)
        } else {
            replayEligibleConversations.remove(conversationID)
        }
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
        if persisted {
            replayEligibleConversations.insert(conversationID)
        } else {
            replayEligibleConversations.remove(conversationID)
        }
        return state
    }

    func resetConversationState(_ conversationID: UUID) async {
        conversationStates[conversationID] = ConversationPipelineState()
        pendingReplayConversations.remove(conversationID)
        replayEligibleConversations.remove(conversationID)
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
        pendingReplayConversations.removeAll()
        replayEligibleConversations.removeAll()
    }

    func state(for conversationID: UUID) async -> HistoryConversationPipelineState {
        startObservationIfNeeded()
        let conversation = await ensureConversationState(conversationID)
        let sessionPhase = latestSessionState?.phase ?? .idle
        let hasActiveSession = (latestSessionState?.provider != nil)
        let pendingReplayCount = pendingReplayConversations.contains(conversationID) ? 1 : 0

        return HistoryConversationPipelineState(
            phase: conversation.phase.asPublicPhase,
            hasCompletedInitialSync: conversation.hasCompletedInitialSync,
            pendingReplayCount: pendingReplayCount,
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
