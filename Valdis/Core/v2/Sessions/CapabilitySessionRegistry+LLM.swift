import Foundation
import Logging

extension CapabilitySessionRegistry {
    private enum LlmPreflightIssue {
        case skip(String)
        case failure(SessionFailure)
    }

    func sessionForLlm() async -> LlmSession? {
        guard let entry = llmConnection else { return nil }
        return await resolveSession(from: entry)
    }

    func ensureLlmConnection(snapshot: ProviderSnapshot?, reconnect: Bool = false) async throws {
        selectedLlmProvider = snapshot
        if reconnect { pendingLlmReconnect = snapshot }
        if let transition = ensureSessionTasks[.llm] { return try await transition.value }
        let transition = Task<Void, Error> { () async throws -> Void in
            defer { ensureSessionTasks[.llm] = nil }
            var target: ProviderSnapshot?
            repeat {
                target = selectedLlmProvider
                let reset = target != nil && pendingLlmReconnect == target
                pendingLlmReconnect = nil
                await applyLlmSelection(target, reconnect: reset)
                // Concurrent recoveries for the same selection share this attempt.
                if reset, pendingLlmReconnect == target { pendingLlmReconnect = nil }
            } while target != selectedLlmProvider || pendingLlmReconnect != nil
        }
        ensureSessionTasks[.llm] = transition
        try await transition.value
    }

    private func applyLlmSelection(_ target: ProviderSnapshot?, reconnect: Bool) async {
        await llmDrain?.value
        guard target == selectedLlmProvider else { return }
        let issue = target.flatMap(getPreflightIssue)
        if issue == nil, let current = llmConnection, current.snapshot == target {
            guard reconnect else { return }
            let state = await sessionStateRegistry.currentState(for: .llm)
            guard target == selectedLlmProvider, state.phase != .connected else { return }
        }
        await teardownLlmConnection(reason: reconnect ? .explicitReset : .selectionChanged, transitioningToNewProvider: target != nil)
        // Both selection and provider-settings observers can replace the target while the old session drains.
        guard let provider = target, provider == selectedLlmProvider else { return }
        if let issue {
            switch issue {
            case .skip(let reason):
                await skipLlmConnection(provider: provider, reason: reason)
            case .failure(let failure):
                await failLlmConnectionPreflight(provider: provider, failure: failure)
            }
            return
        }

        await createLlmSession(snapshot: provider)
    }

    private func createLlmSession(snapshot: ProviderSnapshot) async {
        logger.info(
            "Starting LLM connection",
            metadata: [
                "providerID": .string(snapshot.id.uuidString),
                "baseURL": .string(snapshot.baseURL)
            ]
        )
        emitEvent(.activeProviderChanged(capability: .llm, provider: snapshot))

        await sessionStateRegistry.updateState(for: .llm) { state in
            state.provider = snapshot
            state.phase = .connecting
            state.failure = nil
        }

        let llmFactory = self.llmFactory
        let policy = self.policy
        let task = Task<LlmSession, Error> {
            let result = try await llmFactory.make(snapshot)
            return LlmSession(
                snapshot: snapshot,
                capability: result.capability,
                policy: policy,
                sharedTransport: result.transport
            )
        }

        let connectionID = UUID()
        llmConnection = ConnectionEntry(
            id: connectionID,
            snapshot: snapshot,
            sessionTask: task,
            session: nil
        )

        Task {
            do {
                let session = try await task.value
                await self.handleLlmSessionCreated(session: session, snapshot: snapshot, connectionID: connectionID)
            } catch {
                await self.handleLlmSessionCreationFailed(
                    snapshot: snapshot,
                    connectionID: connectionID,
                    error: error
                )
            }
        }
    }

    private func skipLlmConnection(
        provider: ProviderSnapshot,
        reason: String
    ) async {
        logger.info(
            "Skipping LLM connection",
            metadata: [
                "providerID": .string(provider.id.uuidString),
                "reason": .string(reason)
            ]
        )
        emitEvent(.activeProviderChanged(capability: .llm, provider: provider))
        await sessionStateRegistry.updateState(for: .llm) { state in
            state.provider = provider
            state.phase = .idle
            state.failure = nil
        }
        periodicProbeTasks[.llm]?.cancel()
        periodicProbeTasks.removeValue(forKey: .llm)
    }

    private func failLlmConnectionPreflight(
        provider: ProviderSnapshot,
        failure: SessionFailure
    ) async {
        logger.warning(
            "Failing LLM connection preflight",
            metadata: [
                "providerID": .string(provider.id.uuidString),
                "message": .string(failure.displayMessage)
            ]
        )
        emitEvent(.activeProviderChanged(capability: .llm, provider: provider))
        await sessionStateRegistry.updateState(for: .llm) { state in
            state.provider = provider
            state.phase = .failed
            state.failure = failure
        }
        periodicProbeTasks[.llm]?.cancel()
        periodicProbeTasks.removeValue(forKey: .llm)
    }

    private func getPreflightIssue(provider: ProviderSnapshot) -> LlmPreflightIssue? {
        if provider.connectionType == .serverBacked, provider.hasConfiguredEndpoint == false {
            return .skip("server-backed provider has no endpoint")
        }
        if provider.kind == .ollama, provider.baseURL.nonEmpty == nil {
            return .skip("ollama provider has no endpoint")
        }
        if provider.failsPreflightOnCredentialReadError == false {
            return nil
        }
        let resolvedAuth: ResolvedAuth
        do {
            resolvedAuth = try provider.authCredentials.resolved(using: keychain)
        } catch {
            return .failure(
                SessionFailure(
                    reason: nil,
                    message: nil,
                    occurredAt: .now,
                    appError: AppError(
                        code: .provider(.credentialUnavailable),
                        details: AppErrorDetails([
                            "provider_error": "credential_unavailable",
                            "provider_kind": provider.kind.rawValue
                        ])
                    )
                )
            )
        }
        if provider.failsPreflightOnCredentialReadError, resolvedAuth == .none {
            return .skip("HTTP provider has no credentials")
        }
        return nil
    }

    func performLlmHandshake(
        session: LlmSession,
        snapshot: ProviderSnapshot
    ) async {
        let requestID = UUID()
        do {
            logger.info(
                "LLM handshake listModels",
                metadata: ["providerID": .string(snapshot.id.uuidString)]
            )
            let models = try await session.listModels(LlmModelListRequest(requestID: requestID))
            logger.info(
                "LLM handshake models received",
                metadata: [
                    "providerID": .string(snapshot.id.uuidString),
                    "modelCount": .stringConvertible(models.count)
                ]
            )
            guard isCurrentEntry(
                llmConnection,
                matching: session,
                snapshot: snapshot
            ) else {
                logger.debug(
                    "LLM handshake result ignored for stale session",
                    metadata: ["providerID": .string(snapshot.id.uuidString)]
                )
                return
            }
            logger.info(
                "LLM handshake marking connection ready",
                metadata: ["providerID": .string(snapshot.id.uuidString)]
            )
            let inventory = models.map { model in
                CapabilityInventoryItem.llmModel(
                    id: model.id,
                    displayName: model.displayName ?? displayNameForLlmModel(
                        model.id,
                        provider: snapshot
                    ),
                    metadata: .init(
                        supportedInputs: model.supportedInputs,
                        supportedLanguages: model.supportedLanguages
                    )
                )
            }
            await sessionStateRegistry.updateState(for: .llm) { state in
                state.inventory = inventory
            }
            await markConnectionReady(capability: .llm)
        } catch {
            await handleLlmHandshakeFailure(
                session: session,
                snapshot: snapshot,
                error: error
            )
        }
    }

    private func displayNameForLlmModel(
        _ modelID: String,
        provider: ProviderSnapshot
    ) -> String? {
        guard provider.kind == .apple else { return nil }
        if modelID == ProviderDefaults.LLM.Apple.defaultModelID {
            return ProviderDefaults.LLM.Apple.defaultModelDisplayName
        }
        return nil
    }

    func handleLlmPeriodicProbeFailure(
        session: LlmSession,
        snapshot: ProviderSnapshot,
        error: Error
    ) async {
        guard isCurrentEntry(
            llmConnection,
            matching: session,
            snapshot: snapshot
        ) else {
            logger.debug(
                "LLM periodic probe failure ignored for stale session",
                metadata: [
                    "providerID": .string(snapshot.id.uuidString),
                    "error": .string(String(describing: error))
                ]
            )
            await session.teardown()
            return
        }
        logger.warning("LLM periodic probe failed", metadata: [
            "providerID": .string(snapshot.id.uuidString),
            "error": .string(String(describing: error))
        ])

        guard llmConnection != nil else {
            await session.teardown()
            return
        }

        await emitSyntheticDisconnection(
            capability: .llm,
            reason: error.localizedDescription,
            willRetry: true,
            appError: AppError.from(error)
        )

        guard snapshot.connectionType != .serverBacked else { return }

        guard isCurrentEntry(llmConnection, matching: session, snapshot: snapshot) else { return }
        await retireLlmConnection { registry, _ in
            await session.teardown()
            await registry.schedulePeriodicProbe(for: .llm, immediate: false)
        }
        try? await ensureSession(for: .llm)
    }

    func handleLlmSessionCreated(
        session: LlmSession,
        snapshot: ProviderSnapshot,
        connectionID: UUID
    ) async {
        // If the selection changed while we were connecting, don't attach a stale session.
        guard let currentEntry = llmConnection,
              currentEntry.snapshot == snapshot,
              currentEntry.id == connectionID
        else {
            await session.teardown()
            return
        }

        var entry = currentEntry
        entry.session = session
        entry.sessionTask = Task { session }
        llmConnection = entry

        // This call may suspend; re-check staleness before installing observers.
        var transport: (any TransportConnection)?
        if let transportConnection = await session.transportConnection() {
            guard let latest = llmConnection,
                  latest.snapshot == snapshot,
                  latest.id == connectionID
            else {
                await session.teardown()
                return
            }

            transport = transportConnection
            startTransportObserver(
                capability: .llm,
                transport: transportConnection
            )
        }

        // Handshake для serverBacked случится после коннекта
        if transport == nil {
            await performLlmHandshake(
                session: session,
                snapshot: snapshot
            )
        }
    }

    func handleLlmSessionCreationFailed(
        snapshot: ProviderSnapshot,
        connectionID: UUID,
        error: Error
    ) async {
        guard let currentEntry = llmConnection,
              currentEntry.snapshot == snapshot,
              currentEntry.id == connectionID
        else {
            logger.debug(
                "Ignoring LLM connection failure for stale session",
                metadata: [
                    "providerID": .string(snapshot.id.uuidString),
                    "error": .string(String(describing: error))
                ]
            )
            return
        }
        let appError = transportBoundaryAppError(for: error, snapshot: snapshot)
        await emitSyntheticFailure(
            capability: .llm,
            appError: appError
        )

        logger.error("Failed to start LLM session", metadata: [
            "providerID": .string(snapshot.id.uuidString)
        ])

        if snapshot.connectionType == .serverBacked {
            await teardownLlmConnection(
                reason: .networkLost,
                transitioningToNewProvider: true,
                failureMessage: rawErrorMessage(from: error),
                failureAppError: appError
            )
            let delay = policy.reconnectDelay
            if delay > .zero {
                try? await Task.sleep(for: delay)
            }
            try? await ensureSession(for: .llm)
            return
        }

        stopTransportObserver(for: .llm)
        llmConnection = nil
        await schedulePeriodicProbe(for: .llm, immediate: false)
    }

    func handleLlmHandshakeFailure(
        session: LlmSession,
        snapshot: ProviderSnapshot,
        error: Error
    ) async {
        guard isCurrentEntry(
            llmConnection,
            matching: session,
            snapshot: snapshot
        ) else {
            logger.debug(
                "LLM handshake failure ignored for stale session",
                metadata: [
                    "providerID": .string(snapshot.id.uuidString),
                    "error": .string(String(describing: error))
                ]
            )
            return
        }
        let appError = transportBoundaryAppError(for: error, snapshot: snapshot)
        await emitSyntheticFailure(
            capability: .llm,
            appError: appError
        )
        logger.error("Failed to establish LLM session handshake", metadata: [
            "providerID": .string(snapshot.id.uuidString)
        ])

        if snapshot.connectionType == .serverBacked {
            await teardownLlmConnection(
                reason: .networkLost,
                transitioningToNewProvider: true,
                failureMessage: rawErrorMessage(from: error),
                failureAppError: appError
            )
            let delay = policy.reconnectDelay
            if delay > .zero {
                try? await Task.sleep(for: delay)
            }
            try? await ensureSession(for: .llm)
            return
        }

        guard isCurrentEntry(llmConnection, matching: session, snapshot: snapshot) else { return }
        let rawMessage = rawErrorMessage(from: error)
        await retireLlmConnection { registry, _ in
            await session.teardown()
            await registry.sessionStateRegistry.updateState(for: .llm) { state in
                state.phase = .failed
                state.failure = SessionFailure(reason: .networkLost, message: rawMessage, occurredAt: .now, appError: appError)
            }
            await registry.schedulePeriodicProbe(for: .llm, immediate: false)
        }
    }

    func teardownLlmConnection(
        reason: SessionDisconnectReason,
        transitioningToNewProvider: Bool = false,
        failureMessage: String? = nil,
        failureAppError: AppError? = nil
    ) async {
        await retireLlmConnection { registry, entry in
            await registry.finishLlmTeardown(entry, reason: reason, transitioningToNewProvider: transitioningToNewProvider,
                                             failureMessage: failureMessage, failureAppError: failureAppError)
        }
    }

    private func retireLlmConnection(
        _ finish: @escaping @Sendable (isolated CapabilitySessionRegistry, ConnectionEntry<LlmSession>) async -> Void
    ) async {
        if let llmDrain { return await llmDrain.value }
        guard let entry = llmConnection else { return }
        stopTransportObserver(for: .llm)
        llmConnection = nil
        let drain = Task<Void, Never> { () async -> Void in
            defer { llmDrain = nil }
            await finish(self, entry)
        }
        llmDrain = drain
        await drain.value
    }

    private func finishLlmTeardown(_ entry: ConnectionEntry<LlmSession>, reason: SessionDisconnectReason,
                                   transitioningToNewProvider: Bool, failureMessage: String?, failureAppError: AppError?) async {
        if reason == .networkLost {
            await schedulePeriodicProbe(for: .llm, immediate: false)
        } else if transitioningToNewProvider == false {
            periodicProbeTasks[.llm]?.cancel()
            periodicProbeTasks.removeValue(forKey: .llm)
        }
        await sessionStateRegistry.updateState(for: .llm) { state in
            state.phase = .disconnecting
            state.failure = SessionFailure(
                reason: reason,
                message: failureMessage,
                occurredAt: .now,
                appError: failureAppError
            )
        }
        emitEvent(.willDisconnect(
            capability: .llm,
            provider: entry.snapshot,
            reason: reason
        ))
        entry.sessionTask.cancel()
        if let session = entry.session {
            await session.teardown()
        } else if let session = try? await entry.sessionTask.value {
            await session.teardown()
        }
        let selectionCleared = selectedLlmProvider == nil && (reason == .selectionChanged || reason == .explicitReset)
        if !transitioningToNewProvider || selectionCleared {
            await sessionStateRegistry.updateState(for: .llm) { state in
                state.phase = .idle
                state.provider = nil
                state.failure = nil
            }
            emitEvent(.activeProviderChanged(capability: .llm, provider: nil))
        }
    }

    internal func handleLlmTransportReady() async {
        guard let entry = llmConnection else { return }
        guard let session = await resolveSession(from: entry) else { return }
        await performLlmHandshake(
            session: session,
            snapshot: entry.snapshot
        )
    }

    func scheduleModelUnloadIfNeeded(
        capability: Capability,
        previousProvider: ProviderSnapshot?,
        previousRecord: RoleSelectionRecord?,
        nextProvider: ProviderSnapshot?,
        nextRecord: RoleSelectionRecord?,
        previousEntry: ConnectionEntry<LlmSession>?
    ) {
        guard capability == .llm else { return }
        guard
            let previousProvider,
            previousProvider.kind == .ollama,
            let previousRecord,
            let previousModelID = previousRecord.resourceID.nonEmpty
        else { return }

        let providerChanged = previousProvider != nextProvider
        let modelChanged = nextRecord?.resourceID != previousRecord.resourceID
        guard providerChanged || modelChanged else { return }

        Task { [weak self] in
            await self?.performLlmModelUnload(
                provider: previousProvider,
                modelID: previousModelID,
                entry: previousEntry
            )
        }
    }

    private func performLlmModelUnload(
        provider: ProviderSnapshot,
        modelID: String,
        entry previousEntry: ConnectionEntry<LlmSession>?
    ) async {
        let metadata: Logger.Metadata = [
            "providerId": .string(provider.id.uuidString),
            "modelId": .string(modelID)
        ]
        emitModelLifecycleEvent(
            capability: .llm,
            provider: provider,
            modelID: modelID,
            action: .unload,
            status: .started
        )
        logger.info("LLM model unload scheduled", metadata: metadata)
        do {
            guard
                let entry = previousEntry ?? llmConnection,
                entry.snapshot.id == provider.id,
                let session = await resolveSession(from: entry)
            else {
                logger.info("Skipping LLM model unload: no active session", metadata: metadata)
                emitModelLifecycleEvent(
                    capability: .llm,
                    provider: provider,
                    modelID: modelID,
                    action: .unload,
                    status: .failed,
                    message: "Session unavailable"
                )
                return
            }

            try await session.unloadModel(modelID)
            logger.info("LLM model unload succeeded", metadata: metadata)
            emitModelLifecycleEvent(
                capability: .llm,
                provider: provider,
                modelID: modelID,
                action: .unload,
                status: .succeeded
            )
        } catch is CancellationError {
            logger.warning("LLM model unload cancelled", metadata: metadata)
            emitModelLifecycleEvent(
                capability: .llm,
                provider: provider,
                modelID: modelID,
                action: .unload,
                status: .failed,
                message: "Cancelled"
            )
        } catch {
            var failureMetadata = metadata
            failureMetadata["error"] = .string(String(describing: error))
            logger.warning("LLM model unload failed", metadata: failureMetadata)
            emitModelLifecycleEvent(
                capability: .llm,
                provider: provider,
                modelID: modelID,
                action: .unload,
                status: .failed,
                message: error.localizedDescription
            )
        }
    }
}
