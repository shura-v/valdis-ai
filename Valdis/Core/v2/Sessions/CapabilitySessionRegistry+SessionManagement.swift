import Foundation
import Logging

extension CapabilitySessionRegistry {
    func prewarmTtsForAudioInteraction() async {
        let ttsEntry = ttsConnection
        let ttsSelection = selectionRecords[.tts] ?? nil
        let ttsSession: TtsSession? = if let ttsEntry {
            await resolveSession(from: ttsEntry)
        } else {
            nil
        }

        await prewarmTtsAudioInteraction(
            session: ttsSession,
            selection: ttsSelection
        )
    }

    internal func selectedProvider(for capability: Capability) -> ProviderSnapshot? {
        switch capability {
        case .llm:
            return selectedLlmProvider
        case .stt:
            return selectedSttProvider
        case .tts:
            return selectedTtsProvider
        }
    }

    internal func setSelectedProvider(_ provider: ProviderSnapshot?, capability: Capability) {
        switch capability {
        case .llm:
            selectedLlmProvider = provider
        case .stt:
            selectedSttProvider = provider
        case .tts:
            selectedTtsProvider = provider
        }
    }

    func applySelectionRecord(_ record: RoleSelectionRecord?, capability: Capability) async throws {
        let previousRecord = selectionRecords[capability] ?? nil
        let previousProvider = selectedProvider(for: capability)
        let shouldRefreshLlmInventoryPostSelection = shouldRefreshLlmInventoryPostSelectionApply(
            capability: capability,
            previousProvider: previousProvider,
            nextRecord: record,
            previousRecord: previousRecord
        )
        let shouldRefreshSttHealthPostSelection = capability == .stt
            && previousRecord?.instanceId == record?.instanceId
            && previousRecord?.resourceID != record?.resourceID
        let previousLlmEntry: ConnectionEntry<LlmSession>?
        if capability == .llm {
            previousLlmEntry = llmConnection
        } else {
            previousLlmEntry = nil
        }
        selectionRecords[capability] = record
        logger.info(
            "registry_selection_received",
            metadata: [
                "capability": .string(capability.rawValue),
                "instanceId": .string(record?.instanceId.uuidString ?? "nil"),
                "resourceId": .string(record?.resourceID ?? "nil"),
            ]
        )
        let provider = await resolveProvider(from: record)
        scheduleModelUnloadIfNeeded(
            capability: capability,
            previousProvider: previousProvider,
            previousRecord: previousRecord,
            nextProvider: provider,
            nextRecord: record,
            previousEntry: previousLlmEntry
        )
        setSelectedProvider(provider, capability: capability)

        try await ensureSession(for: capability)

        if shouldRefreshSttHealthPostSelection,
           let entry = sttConnection,
           let session = await resolveSession(from: entry) {
            await sessionStateRegistry.updateState(for: .stt) { state in
                state.phase = .connecting
                state.failure = nil
                state.selectedResourceHealth = nil
            }
            await performSttHandshake(
                session: session,
                snapshot: entry.snapshot,
                connectionEntry: entry
            )
        }

        let snapshots = providerInventories[capability] ?? []
        await refreshSelectionFromInventory(
            capability: capability,
            snapshots: snapshots,
            forceNilOnMissing: false
        )

        if shouldRefreshLlmInventoryPostSelection {
            await refreshLlmInventoryPostSelectionApply()
        }
    }

    private func shouldRefreshLlmInventoryPostSelectionApply(
        capability: Capability,
        previousProvider: ProviderSnapshot?,
        nextRecord: RoleSelectionRecord?,
        previousRecord: RoleSelectionRecord?
    ) -> Bool {
        guard capability == .llm else { return false }
        guard let previousProvider, previousProvider.id == nextRecord?.instanceId else { return false }
        return previousRecord?.resourceID != nextRecord?.resourceID
    }

    private func refreshLlmInventoryPostSelectionApply() async {
        let state = await sessionStateRegistry.currentState(for: .llm)
        guard state.phase == .connected else {
            logger.debug(
                "llm_post_selection_inventory_refresh_skipped",
                metadata: ["phase": .string(state.phase.rawValue)]
            )
            return
        }
        logger.info("llm_post_selection_inventory_refresh")
        await performConnectedInventoryRefresh(capability: .llm)
    }

    func withLlmSession<R>(
        _ body: @Sendable (LlmSession, SessionState) async throws -> R
    ) async throws -> R {
        guard let entry = llmConnection else {
            throw await sessionAccessError(for: .llm)
        }
        guard let session = await resolveSession(from: entry) else {
            throw await sessionAccessError(for: .llm)
        }
        let state = await sessionStateRegistry.currentState(for: .llm)
        return try await body(session, state)
    }

    func withSttSession<R>(
        _ body: @Sendable (SttSession, SessionState) async throws -> R
    ) async throws -> R {
        guard let entry = sttConnection else {
            throw await sessionAccessError(for: .stt)
        }
        guard let session = await resolveSession(from: entry) else {
            throw await sessionAccessError(for: .stt)
        }
        let state = await sessionStateRegistry.currentState(for: .stt)
        return try await body(session, state)
    }

    func withTtsSession<R>(
        _ body: @Sendable (TtsSession, SessionState) async throws -> R
    ) async throws -> R {
        guard let entry = ttsConnection else {
            throw await sessionAccessError(for: .tts)
        }
        guard let session = await resolveSession(from: entry) else {
            throw await sessionAccessError(for: .tts)
        }
        let state = await sessionStateRegistry.currentState(for: .tts)
        return try await body(session, state)
    }

    func withHistorySession(_ body: @Sendable (HistorySession) async -> Void) async {
        guard let session = await sessionForHistory() else { return }
        await body(session)
    }

    internal func ensureSession(for capability: Capability) async throws {
        let connect: @Sendable () async throws -> Void
        switch capability {
        case .llm: return try await ensureLlmConnection(snapshot: selectedLlmProvider)
        case .stt: connect = { try await self.ensureSttConnection(snapshot: self.selectedSttProvider) }
        case .tts: connect = { try await self.ensureTtsConnection(snapshot: self.selectedTtsProvider) }
        }
        let selectionAtStart = selectedProvider(for: capability)
        if ensureSessionTasks[capability] != nil,
            ensureSessionSelections[capability] != selectionAtStart
        {
            ensureSessionTasks[capability] = nil
            ensureSessionSelections[capability] = nil
        }
        if let existingTask = ensureSessionTasks[capability] {
            do {
                _ = try await existingTask.value
            } catch {
                if selectedProvider(for: capability) != selectionAtStart {
                    try await ensureSession(for: capability)
                    return
                }
                throw error
            }
            if selectedProvider(for: capability) != selectionAtStart {
                try await ensureSession(for: capability)
            }
            return
        }

        let task = Task<Void, Error> { try await connect() }

        ensureSessionTasks[capability] = task
        ensureSessionSelections[capability] = selectionAtStart
        defer {
            ensureSessionTasks[capability] = nil
            ensureSessionSelections[capability] = nil
        }
        do {
            _ = try await task.value
        } catch {
            if selectedProvider(for: capability) != selectionAtStart {
                try await ensureSession(for: capability)
                return
            }
            throw error
        }
        if selectedProvider(for: capability) != selectionAtStart {
            try await ensureSession(for: capability)
        }
    }

    func ensurePersistentConnections() async {
        for capability in Capability.allCases {
            let state = await sessionStateRegistry.currentState(for: capability)
            guard let provider = state.provider ?? selectedProvider(for: capability),
                  provider.requiresPersistentConnection
            else { continue }
            if state.phase == .connected {
                continue
            }
            await reconnectPersistentConnection(
                capability: capability,
                provider: provider
            )
        }
    }

    private func reconnectPersistentConnection(
        capability: Capability,
        provider: ProviderSnapshot
    ) async {
        switch capability {
        case .llm:
            guard provider == selectedLlmProvider else { return }
            try? await ensureLlmConnection(snapshot: provider, reconnect: true)
        case .stt:
            await teardownSttConnection(reason: .explicitReset, transitioningToNewProvider: true)
            await startSttConnection(snapshot: provider)
        case .tts:
            await teardownTtsConnection(reason: .explicitReset, transitioningToNewProvider: true)
            try? await startTtsConnection(snapshot: provider)
        }
    }

    internal func resolveProvider(from record: RoleSelectionRecord?) async -> ProviderSnapshot? {
        guard
            let record,
            record.instanceId != IdGenerator.null
        else {
            return nil
        }
        return await providerInstances.snapshot(record.instanceId)
    }

    internal func resolveSession<Session>(from entry: ConnectionEntry<Session>) async -> Session? {
        if let session = entry.session {
            return session
        }
        return try? await entry.sessionTask.value
    }

    private func sessionAccessError(for capability: Capability) async -> AppError {
        var state = await sessionStateRegistry.currentState(for: capability)
        if state.provider == nil {
            state.provider = selectedProvider(for: capability)
        }

        switch capability {
        case .llm:
            return AppError.inferenceSessionUnavailable(state, capability: capability)

        case .stt:
            guard let provider = state.provider else {
                return AppError(
                    code: .provider(.unavailable),
                    details: AppErrorDetails([
                        "session_error": "provider_unavailable",
                        "capability": capability.rawValue
                    ])
                )
            }

            if let failure = state.failure?.appError,
               failure.code.isRecoverableSessionIssue
            {
                return failure
            }

            let code: AppErrorCode = provider.conversationAuthority.isServerBacked
                ? .realtime(.sessionUnavailable)
                : .provider(.sessionUnavailable)
            return AppError(
                code: code,
                details: AppErrorDetails([
                    "session_error": "session_unavailable",
                    "capability": capability.rawValue,
                    "provider_kind": provider.kind.rawValue,
                    "session_phase": state.phase.rawValue
                ])
            )

        case .tts:
            guard state.provider != nil else {
                return AppError(
                    code: .session(.unavailable(.tts)),
                    details: AppErrorDetails([
                        "session_error": "provider_unavailable",
                        "capability": capability.rawValue
                    ])
                )
            }

            if let failure = state.failure?.appError {
                switch failure.code {
                case .tts(.capabilityUnavailable),
                     .tts(.misconfigured),
                     .tts(.selectionMissing),
                     .tts(.voiceNotSelected),
                     .tts(.voiceUnavailable),
                     .tts(.sessionReset),
                     .tts(.playbackEndedEarly):
                    return failure
                case .provider(.sessionUnavailable), .realtime(.sessionUnavailable):
                    return AppError(
                        code: .session(.unavailable(.tts)),
                        context: failure.context,
                        details: failure.details,
                        underlying: failure.underlying
                    )
                case .provider(.sessionNotConnected):
                    return AppError(
                        code: .session(.notConnected(.tts)),
                        context: failure.context,
                        details: failure.details,
                        underlying: failure.underlying
                    )
                case .provider(.sessionProviderMismatch), .realtime(.sessionProviderMismatch):
                    return AppError(
                        code: .session(.providerChanged(.tts)),
                        context: failure.context,
                        details: failure.details,
                        underlying: failure.underlying
                    )
                case .session(.unavailable(.tts)),
                     .session(.notConnected(.tts)),
                     .session(.providerChanged(.tts)):
                    return failure
                default:
                    return failure
                }
            }

            return AppError(
                code: .session(.unavailable(.tts)),
                details: AppErrorDetails([
                    "session_error": "session_unavailable",
                    "capability": capability.rawValue,
                    "provider_kind": state.provider?.kind.rawValue ?? "",
                    "session_phase": state.phase.rawValue
                ])
            )
        }
    }

    @discardableResult
    internal func updateState(
        for capability: Capability,
        _ mutation: @Sendable (inout SessionState) -> Void
    ) async -> SessionState {
        await sessionStateRegistry.updateState(
            for: capability,
            mutation: mutation
        )
    }

    internal func isCurrentEntry<Session>(
        _ entry: ConnectionEntry<Session>?,
        matching session: Session,
        snapshot: ProviderSnapshot
    ) -> Bool where Session: AnyObject & Sendable {
        guard let entry,
            let currentSession = entry.session
        else { return false }
        guard ObjectIdentifier(currentSession) == ObjectIdentifier(session) else {
            return false
        }
        return entry.snapshot == snapshot
    }

    private func prewarmTtsAudioInteraction(
        session: TtsSession?,
        selection: RoleSelectionRecord?
    ) async {
        guard let session,
              let modelID = selection?.resourceID.nonEmpty else { return }
        do {
            try await session.prewarm(TtsPrewarmRequest(modelID: modelID))
        } catch {
            let appError = AppError.from(error)
            logger.warning(
                "tts_prewarm_failed",
                metadata: [
                    "modelID": .string(modelID),
                    "error": .string(String(describing: appError))
                ]
            )
        }
    }

}
