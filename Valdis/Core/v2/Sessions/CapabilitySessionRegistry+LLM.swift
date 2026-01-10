import Foundation
import Logging

extension CapabilitySessionRegistry {
    func sessionForLlm() async -> LlmSession? {
        guard let entry = llmConnection else { return nil }
        return await resolveSession(from: entry)
    }

    func ensureLlmConnection(snapshot: ProviderSnapshot?) async throws {
        if let snapshot {
            if snapshot.connectionType == .serverBacked, snapshot.hasConfiguredEndpoint == false {
                logger.info(
                    "Skipping LLM connection: server-backed provider has no endpoint",
                    metadata: ["providerID": .string(snapshot.id.uuidString)]
                )
                await teardownLlmConnection(reason: .selectionChanged, transitioningToNewProvider: true)
                emitEvent(.activeProviderChanged(capability: .llm, provider: snapshot))
                await sessionStateRegistry.updateState(for: .llm) { state in
                    state.provider = snapshot
                    state.phase = .idle
                    state.failure = nil
                }
                periodicProbeTasks[.llm]?.cancel()
                periodicProbeTasks.removeValue(forKey: .llm)
                return
            }
            if snapshot.kind == .ollama, snapshot.baseURL.nonEmpty == nil {
                logger.info(
                    "Skipping LLM connection: ollama provider has no endpoint",
                    metadata: ["providerID": .string(snapshot.id.uuidString)]
                )
                await teardownLlmConnection(reason: .selectionChanged, transitioningToNewProvider: true)
                emitEvent(.activeProviderChanged(capability: .llm, provider: snapshot))
                await sessionStateRegistry.updateState(for: .llm) { state in
                    state.provider = snapshot
                    state.phase = .idle
                    state.failure = nil
                }
                periodicProbeTasks[.llm]?.cancel()
                periodicProbeTasks.removeValue(forKey: .llm)
                return
            }
            let resolvedAuth = (try? snapshot.authCredentials.resolved(using: .live)) ?? .none
            if (snapshot.kind == .openAICompatible || snapshot.kind == .anthropic), resolvedAuth == .none {
                logger.info(
                    "Skipping LLM connection: HTTP provider has no credentials",
                    metadata: ["providerID": .string(snapshot.id.uuidString)]
                )
                await teardownLlmConnection(reason: .selectionChanged, transitioningToNewProvider: true)
                emitEvent(.activeProviderChanged(capability: .llm, provider: snapshot))
                await sessionStateRegistry.updateState(for: .llm) { state in
                    state.provider = snapshot
                    state.phase = .idle
                    state.failure = nil
                }
                periodicProbeTasks[.llm]?.cancel()
                periodicProbeTasks.removeValue(forKey: .llm)
                return
            }

            if let current = llmConnection, current.snapshot == snapshot {
                return
            }

            await teardownLlmConnection(reason: .selectionChanged, transitioningToNewProvider: true)
            await startLlmConnection(snapshot: snapshot)
        } else {
            await teardownLlmConnection(reason: .selectionChanged)
        }
    }

    func startLlmConnection(snapshot: ProviderSnapshot) async {
        logger.info(
            "Starting LLM connection",
            metadata: [
                "providerID": .string(snapshot.id.uuidString),
                "baseURL": .string(snapshot.baseURL)
            ]
        )
        emitEvent(.activeProviderChanged(capability: .llm, provider: snapshot))
        pendingRehandshake[.llm] = false
        cancelLlmHandshakeRetry()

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
                await self.finishLlmConnectionSuccess(session: session)
            } catch {
                await self.finishLlmConnectionFailure(
                    snapshot: snapshot,
                    connectionID: connectionID,
                    error: error
                )
            }
        }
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
            let warning = await session.modelListError(for: requestID)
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
                    )
                )
            }
            await sessionStateRegistry.updateState(for: .llm) { state in
                state.inventory = inventory
            }
            await markConnectionReady(capability: .llm)
            if let warning {
                await sessionStateRegistry.updateState(for: .llm) { state in
                    state.failure = SessionFailure(
                        reason: nil,
                        message: warning,
                        occurredAt: .now
                    )
                }
            }
        } catch {
            await handleLlmHandshakeFailure(
                session: session,
                snapshot: snapshot,
                error: error
            )
        }
    }

    func rehandshakeLlmConnection() async {
        guard let entry = llmConnection,
              let session = await resolveSession(from: entry)
        else { return }
        await performLlmHandshake(
            session: session,
            snapshot: entry.snapshot
        )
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
            willRetry: true
        )

        guard snapshot.connectionType != .serverBacked else { return }

        stopTransportObserver(for: .llm)
        llmConnection = nil
        await session.teardown()
        await schedulePeriodicProbe(for: .llm, immediate: false)

        try? await ensureSession(for: .llm)
    }

    func finishLlmConnectionSuccess(session: LlmSession) async {
        guard var entry = llmConnection else {
            await session.teardown()
            return
        }
        entry.session = session
        entry.sessionTask = Task { session }
        llmConnection = entry
        if let transport = await session.transportConnection() {
            startTransportObserver(
                capability: .llm,
                transport: transport
            )
        }
        await performLlmHandshake(
            session: session,
            snapshot: entry.snapshot
        )
    }

    func finishLlmConnectionFailure(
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
        await emitSyntheticFailure(
            capability: .llm,
            message: error.localizedDescription
        )
        stopTransportObserver(for: .llm)
        llmConnection = nil
        if snapshot.connectionType != .serverBacked {
            await schedulePeriodicProbe(for: .llm, immediate: false)
        }
        scheduleLlmHandshakeRetry()

        logger.error("Failed to start LLM session", metadata: [
            "providerID": .string(snapshot.id.uuidString)
        ])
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
        await emitSyntheticFailure(
            capability: .llm,
            message: error.localizedDescription
        )
        logger.error("Failed to establish LLM session handshake", metadata: [
            "providerID": .string(snapshot.id.uuidString)
        ])

        if snapshot.connectionType == .serverBacked {
            markRehandshakePending(.llm)
            scheduleLlmHandshakeRetry()
            return
        }

        stopTransportObserver(for: .llm)
        llmConnection = nil
        await session.teardown()
        await sessionStateRegistry.updateState(for: .llm) { state in
            state.phase = .failed
            state.failure = SessionFailure(
                reason: .networkLost,
                message: error.localizedDescription,
                occurredAt: .now
            )
        }
        await schedulePeriodicProbe(for: .llm, immediate: false)
        scheduleLlmHandshakeRetry()
    }

    func teardownLlmConnection(
        reason: SessionDisconnectReason,
        transitioningToNewProvider: Bool = false
    ) async {
        guard let entry = llmConnection else { return }
        cancelLlmHandshakeRetry()
        stopTransportObserver(for: .llm)
        llmConnection = nil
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
                message: nil,
                occurredAt: .now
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
        if transitioningToNewProvider == false {
            await sessionStateRegistry.updateState(for: .llm) { state in
                state.phase = .idle
                state.provider = nil
                state.failure = nil
            }
            emitEvent(.activeProviderChanged(capability: .llm, provider: nil))
        }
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
