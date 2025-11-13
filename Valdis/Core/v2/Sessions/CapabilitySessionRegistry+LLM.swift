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
                await sessionStateRegistry.setConnectionKey(nil, for: .llm)
                await sessionStateRegistry.updateState(for: .llm) { state in
                    state.provider = snapshot
                    state.phase = .idle
                    state.failure = nil
                }
                periodicProbeTasks[.llm]?.cancel()
                periodicProbeTasks.removeValue(forKey: .llm)
                return
            }
            if var current = llmConnection, current.snapshot == snapshot {
                if current.snapshot != snapshot {
                    current.snapshot = snapshot
                    llmConnection = current
                    await sessionStateRegistry.updateState(for: Capability.llm) { state in
                        state.provider = snapshot
                    }
                }
                return
            }
            await teardownLlmConnection(reason: .selectionChanged, transitioningToNewProvider: true)
            await startLlmConnection(snapshot: snapshot)
        } else {
            await teardownLlmConnection(reason: .selectionChanged)
        }
    }

    func startLlmConnection(snapshot: ProviderSnapshot) async {
        let connectionId = UUID()
        logger.info(
            "Starting LLM connection",
            metadata: [
                "providerID": .string(snapshot.id.uuidString),
                "connectionId": .string(connectionId.uuidString)
            ]
        )
        emitEvent(CapabilitySessionRegistryEvent.activeProviderChanged(capability: Capability.llm, provider: snapshot))
        await sessionStateRegistry.setConnectionKey(connectionId, for: .llm)
        await sessionStateRegistry.updateState(for: Capability.llm) { state in
            state.provider = snapshot
            state.phase = SessionPhase.connecting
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

        llmConnection = ConnectionEntry(
            snapshot: snapshot,
            connectionId: connectionId,
            sessionTask: task,
            session: nil
        )

        Task {
            do {
                let session = try await task.value
                await self.finishLlmConnectionSuccess(connectionId: connectionId, session: session)
            } catch {
                await self.finishLlmConnectionFailure(connectionId: connectionId, snapshot: snapshot, error: error)
            }
        }
    }

    func performLlmHandshake(connectionId: UUID, session: LlmSession, snapshot: ProviderSnapshot) async {
        do {
            logger.info(
                "LLM handshake listModels",
                metadata: [
                    "providerID": .string(snapshot.id.uuidString),
                    "connectionId": .string(connectionId.uuidString)
                ]
            )
            let models = try await session.listModels(LlmModelListRequest(requestID: UUID()))
            let inventory = models.map { CapabilityInventoryItem.llmModel(id: $0) }
            await sessionStateRegistry.updateState(for: .llm, expectConnectionId: connectionId) { state in
                state.inventory = inventory
            }
            guard let current = llmConnection, current.connectionId == connectionId else { return }
            await markConnectionReady(capability: Capability.llm, connectionId: connectionId)
        } catch {
            await handleLlmHandshakeFailure(connectionId: connectionId, session: session, snapshot: snapshot, error: error)
        }
    }

    func rehandshakeLlmConnection(connectionId: UUID) async {
        guard let entry = llmConnection, entry.connectionId == connectionId else { return }
        guard let session = await resolveSession(from: entry) else { return }
        await performLlmHandshake(connectionId: connectionId, session: session, snapshot: entry.snapshot)
    }

    func handleLlmPeriodicProbeFailure(
        connectionId: UUID,
        session: LlmSession,
        snapshot: ProviderSnapshot,
        error: Error
    ) async {
        logger.warning("LLM periodic probe failed", metadata: [
            "providerID": .string(snapshot.id.uuidString),
            "error": .string(String(describing: error))
        ])

        guard llmConnection?.connectionId == connectionId else {
            await session.teardown()
            return
        }

        await emitSyntheticDisconnection(
            capability: .llm,
            connectionId: connectionId,
            reason: error.localizedDescription,
            willRetry: true
        )

        guard snapshot.connectionType != .serverBacked else { return }

        stopTransportObserver(for: .llm)
        llmConnection = nil
        await session.teardown()
        await schedulePeriodicProbe(for: .llm, immediate: false)

        try? await ensureSession(for: Capability.llm)
    }

    func finishLlmConnectionSuccess(connectionId: UUID, session: LlmSession) async {
        guard var entry = llmConnection, entry.connectionId == connectionId else {
            await session.teardown()
            return
        }
        entry.session = session
        entry.sessionTask = Task { session }
        llmConnection = entry
        if let transport = await session.transportConnection() {
            startTransportObserver(
                capability: Capability.llm,
                connectionId: connectionId,
                transport: transport
            )
        }
        await performLlmHandshake(connectionId: connectionId, session: session, snapshot: entry.snapshot)
    }

    func finishLlmConnectionFailure(connectionId: UUID, snapshot: ProviderSnapshot, error: Error) async {
        guard llmConnection?.connectionId == connectionId else { return }
        await emitSyntheticFailure(
            capability: .llm,
            connectionId: connectionId,
            message: error.localizedDescription
        )
        guard snapshot.connectionType != .serverBacked else {
            logger.error("Failed to start LLM session", metadata: [
                "providerID": .string(snapshot.id.uuidString)
            ])
            return
        }
        stopTransportObserver(for: .llm)
        llmConnection = nil
        await schedulePeriodicProbe(for: .llm, immediate: false)
        await sessionStateRegistry.setConnectionKey(nil, for: .llm)

        logger.error("Failed to start LLM session", metadata: [
            "providerID": .string(snapshot.id.uuidString)
        ])
    }

    func handleLlmHandshakeFailure(
        connectionId: UUID,
        session: LlmSession,
        snapshot: ProviderSnapshot,
        error: Error
    ) async {
        guard llmConnection?.connectionId == connectionId else { return }
        await emitSyntheticFailure(
            capability: .llm,
            connectionId: connectionId,
            message: error.localizedDescription
        )
        logger.error("Failed to establish LLM session handshake", metadata: [
            "providerID": .string(snapshot.id.uuidString)
        ])

        if snapshot.connectionType == .serverBacked {
            scheduleLlmHandshakeRetry(connectionId: connectionId)
            return
        }

        stopTransportObserver(for: Capability.llm)
        llmConnection = nil
        await session.teardown()
        await sessionStateRegistry.updateState(for: Capability.llm, expectConnectionId: connectionId) { state in
            state.phase = SessionPhase.failed
            state.failure = SessionFailure(
                reason: .networkLost,
                message: error.localizedDescription,
                occurredAt: .now
            )
        }
        await schedulePeriodicProbe(for: Capability.llm, immediate: false)
        await sessionStateRegistry.setConnectionKey(nil, for: .llm)
    }

    func teardownLlmConnection(
        reason: SessionDisconnectReason,
        transitioningToNewProvider: Bool = false
    ) async {
        guard let entry = llmConnection else { return }
        cancelLlmHandshakeRetry(connectionId: entry.connectionId)
        stopTransportObserver(for: Capability.llm)
        llmConnection = nil
        let connectionId = entry.connectionId
        if reason == .networkLost {
            await self.schedulePeriodicProbe(for: Capability.llm, immediate: false)
        } else if transitioningToNewProvider == false {
            periodicProbeTasks[Capability.llm]?.cancel()
            periodicProbeTasks.removeValue(forKey: Capability.llm)
        }
        await sessionStateRegistry.updateState(for: Capability.llm, expectConnectionId: connectionId) { state in
            state.phase = SessionPhase.disconnecting
            state.failure = SessionFailure(
                reason: reason,
                message: nil,
                occurredAt: .now
            )
        }
        emitEvent(CapabilitySessionRegistryEvent.willDisconnect(
            capability: Capability.llm,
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
            await sessionStateRegistry.updateState(for: Capability.llm, expectConnectionId: connectionId) { state in
                state.phase = SessionPhase.idle
                state.provider = nil
                state.failure = nil
            }
            emitEvent(CapabilitySessionRegistryEvent.activeProviderChanged(capability: Capability.llm, provider: nil))
        }
        await sessionStateRegistry.setConnectionKey(nil, for: .llm)
    }

}
