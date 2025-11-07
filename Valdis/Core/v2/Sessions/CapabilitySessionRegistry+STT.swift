import Foundation

extension CapabilitySessionRegistry {
    func sessionForStt(connectionId: UUID?) async -> SttSession? {
        if let connectionId {
            if let entry = disconnectingSttConnections[connectionId] {
                return await resolveSession(from: entry)
            }
            guard let entry = sttConnection, entry.connectionId == connectionId else { return nil }
            return await resolveSession(from: entry)
        }
        guard let entry = sttConnection else { return nil }
        return await resolveSession(from: entry)
    }

    func ensureSttConnection(snapshot: ProviderSnapshot?) async throws {
        if let snapshot {
            if var current = sttConnection, current.snapshot == snapshot {
                if current.snapshot != snapshot {
                    let connectionId = current.connectionId
                    current.snapshot = snapshot
                    sttConnection = current
                    await sessionStateRegistry.updateState(for: Capability.stt) { state in
                        guard state.connectionId == connectionId else { return }
                        state.provider = snapshot
                    }
                }
                return
            }
            await teardownSttConnection(reason: .selectionChanged, transitioningToNewProvider: true)
            await startSttConnection(snapshot: snapshot)
        } else {
            await teardownSttConnection(reason: .selectionChanged)
        }
    }

    func startSttConnection(snapshot: ProviderSnapshot) async {
        let connectionId = UUID()
        emitEvent(CapabilitySessionRegistryEvent.activeProviderChanged(capability: Capability.stt, provider: snapshot))
        await sessionStateRegistry.updateState(for: Capability.stt) { state in
            state.connectionId = connectionId
            state.provider = snapshot
            state.phase = SessionPhase.connecting
            state.failure = nil
        }

        let sttFactory = self.sttFactory
        let policy = self.policy
        let task = Task<SttSession, Error> {
            let capability = try await sttFactory.make(snapshot)
            return SttSession(
                snapshot: snapshot,
                capability: capability,
                policy: policy
            )
        }

        sttConnection = ConnectionEntry(
            snapshot: snapshot,
            connectionId: connectionId,
            sessionTask: task,
            session: nil
        )

        Task {
            do {
                let session = try await task.value
                await self.finishSttConnectionSuccess(connectionId: connectionId, session: session)
            } catch {
                await self.finishSttConnectionFailure(connectionId: connectionId, snapshot: snapshot, error: error)
            }
        }
    }

    func performSttHandshake(connectionId: UUID, session: SttSession, snapshot: ProviderSnapshot) async {
        do {
            try await session.listModels(SttModelListRequest(requestID: UUID()))
            guard let current = sttConnection, current.connectionId == connectionId else { return }
            await markConnectionReady(capability: Capability.stt, connectionId: connectionId)
        } catch {
            await handleSttHandshakeFailure(connectionId: connectionId, session: session, snapshot: snapshot, error: error)
        }
    }

    func handleSttPeriodicProbeFailure(
        connectionId: UUID,
        session: SttSession,
        snapshot: ProviderSnapshot,
        error: Error
    ) async {
        logger.warning("STT periodic probe failed", metadata: [
            "providerID": .string(snapshot.id.uuidString),
            "error": .string(String(describing: error))
        ])

        await handleSttHandshakeFailure(
            connectionId: connectionId,
            session: session,
            snapshot: snapshot,
            error: error
        )

        try? await ensureSession(for: Capability.stt)
    }

    func finishSttConnectionSuccess(connectionId: UUID, session: SttSession) async {
        guard var entry = sttConnection, entry.connectionId == connectionId else {
            await session.teardown()
            return
        }
        entry.session = session
        entry.sessionTask = Task { session }
        sttConnection = entry
        await performSttHandshake(connectionId: connectionId, session: session, snapshot: entry.snapshot)
    }

    func finishSttConnectionFailure(connectionId: UUID, snapshot: ProviderSnapshot, error: Error) async {
        guard sttConnection?.connectionId == connectionId else { return }
        sttConnection = nil
        await sessionStateRegistry.updateState(for: Capability.stt) { state in
            guard state.connectionId == connectionId else { return }
            state.phase = SessionPhase.failed
            state.failure = SessionFailure(
                reason: nil,
                message: error.localizedDescription,
                occurredAt: .now
            )
        }
        await schedulePeriodicProbe(for: Capability.stt, immediate: false)

        logger.error("Failed to start STT session", metadata: [
            "providerID": .string(snapshot.id.uuidString)
        ])
    }

    func handleSttHandshakeFailure(
        connectionId: UUID,
        session: SttSession,
        snapshot: ProviderSnapshot,
        error: Error
    ) async {
        guard sttConnection?.connectionId == connectionId else {
            await session.teardown()
            return
        }
        sttConnection = nil
        await session.teardown()
        await sessionStateRegistry.updateState(for: Capability.stt) { state in
            guard state.connectionId == connectionId else { return }
            state.phase = SessionPhase.failed
            state.failure = SessionFailure(
                reason: .networkLost,
                message: error.localizedDescription,
                occurredAt: .now
            )
        }
        await schedulePeriodicProbe(for: Capability.stt, immediate: false)
        logger.error("Failed to establish STT session handshake", metadata: [
            "providerID": .string(snapshot.id.uuidString)
        ])
    }

    func teardownSttConnection(
        reason: SessionDisconnectReason,
        transitioningToNewProvider: Bool = false
    ) async {
        guard let entry = sttConnection else { return }
        await self.awaitLeaseBarrier(capability: Capability.stt, connectionId: entry.connectionId)
        sttConnection = nil
        let connectionId = entry.connectionId
        let shouldAwaitHooks = reason != .networkLost
        if shouldAwaitHooks {
            disconnectingSttConnections[connectionId] = entry
        }
        if reason == .networkLost {
            await self.schedulePeriodicProbe(for: Capability.stt, immediate: false)
        } else if transitioningToNewProvider == false {
            periodicProbeTasks[Capability.stt]?.cancel()
            periodicProbeTasks.removeValue(forKey: Capability.stt)
        }
        await sessionStateRegistry.updateState(for: Capability.stt) { state in
            guard state.connectionId == connectionId else { return }
            state.phase = SessionPhase.disconnecting
            state.failure = nil
        }
        if shouldAwaitHooks {
            await sessionStateRegistry.runBeforeDisconnectHooks(
                capability: Capability.stt,
                connectionId: connectionId,
                reason: reason
            )
            disconnectingSttConnections.removeValue(forKey: connectionId)
        } else {
            await sessionStateRegistry.clearDisconnectHooks(capability: Capability.stt, connectionId: connectionId)
        }
        emitEvent(CapabilitySessionRegistryEvent.willDisconnect(
            capability: Capability.stt,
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
            await sessionStateRegistry.updateState(for: Capability.stt) { state in
                guard state.connectionId == connectionId else { return }
                state.phase = SessionPhase.idle
                state.connectionId = nil
                state.provider = nil
                state.failure = nil
            }
            emitEvent(CapabilitySessionRegistryEvent.activeProviderChanged(capability: Capability.stt, provider: nil))
        }
    }
}
