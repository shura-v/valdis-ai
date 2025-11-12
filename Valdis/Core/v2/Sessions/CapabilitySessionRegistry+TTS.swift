import Foundation

extension CapabilitySessionRegistry {
    func sessionForTts(connectionId: UUID?) async -> TtsSession? {
        if let connectionId {
            if let entry = disconnectingTtsConnections[connectionId] {
                return await resolveSession(from: entry)
            }
            guard let entry = ttsConnection, entry.connectionId == connectionId else { return nil }
            return await resolveSession(from: entry)
        }
        guard let entry = ttsConnection else { return nil }
        return await resolveSession(from: entry)
    }

    func ensureTtsConnection(snapshot: ProviderSnapshot?) async throws {
        if let snapshot {
            if var current = ttsConnection, current.snapshot == snapshot {
                if current.snapshot != snapshot {
                    let connectionId = current.connectionId
                    current.snapshot = snapshot
                    ttsConnection = current
                    await sessionStateRegistry.updateState(for: Capability.tts) { state in
                        guard state.connectionId == connectionId else { return }
                        state.provider = snapshot
                    }
                }
                return
            }
            logger.debug("Starting TTS connection", metadata: [
                "provider": .string(snapshot.id.uuidString),
                "kind": .string(snapshot.kind.rawValue),
                "baseURL": .string(snapshot.baseURL)
            ])
            await teardownTtsConnection(reason: .selectionChanged, transitioningToNewProvider: true)
            await startTtsConnection(snapshot: snapshot)
        } else {
            await teardownTtsConnection(reason: .selectionChanged)
        }
    }

    func startTtsConnection(snapshot: ProviderSnapshot) async {
        let connectionId = UUID()
        emitEvent(CapabilitySessionRegistryEvent.activeProviderChanged(capability: Capability.tts, provider: snapshot))
        await sessionStateRegistry.updateState(for: Capability.tts) { state in
            state.connectionId = connectionId
            state.provider = snapshot
            state.phase = SessionPhase.connecting
            state.failure = nil
        }

        let ttsFactory = self.ttsFactory
        let policy = self.policy
        let task = Task<TtsSession, Error> {
            let capability = try await ttsFactory.make(snapshot)
            return TtsSession(
                snapshot: snapshot,
                capability: capability,
                policy: policy
            )
        }

        ttsConnection = ConnectionEntry(
            snapshot: snapshot,
            connectionId: connectionId,
            sessionTask: task,
            session: nil
        )

        Task {
            do {
                let session = try await task.value
                logger.debug("TTS session created", metadata: [
                    "provider": .string(snapshot.id.uuidString),
                    "connection": .string(connectionId.uuidString)
                ])
                await self.finishTtsConnectionSuccess(connectionId: connectionId, session: session)
            } catch {
                logger.warning("TTS session failed", metadata: [
                    "provider": .string(snapshot.id.uuidString),
                    "connection": .string(connectionId.uuidString),
                    "error": .string(String(describing: error))
                ])
                await self.finishTtsConnectionFailure(connectionId: connectionId, snapshot: snapshot, error: error)
            }
        }
    }

    func performTtsHandshake(connectionId: UUID, session: TtsSession, snapshot: ProviderSnapshot) async {
        let requestID = UUID()
        let stream = await session.events()
        let voicesTask = Task<[TTSVoice], Error> {
            try await self.waitForTtsVoiceList(stream: stream, requestID: requestID)
        }
        defer { voicesTask.cancel() }

        do {
            logger.debug("TTS handshake listModels", metadata: [
                "provider": .string(snapshot.id.uuidString),
                "connection": .string(connectionId.uuidString),
                "requestID": .string(requestID.uuidString)
            ])
            try await session.listModels(TtsModelListRequest(requestID: requestID))
            let voices = try await voicesTask.value
            let inventory = voices.map { CapabilityInventoryItem.ttsVoice($0) }
            await sessionStateRegistry.updateState(for: .tts) { state in
                guard state.connectionId == connectionId else { return }
                state.inventory = inventory
            }
            guard let current = ttsConnection, current.connectionId == connectionId else { return }
            logger.debug("TTS handshake succeeded", metadata: [
                "provider": .string(snapshot.id.uuidString),
                "connection": .string(connectionId.uuidString)
            ])
            await markConnectionReady(capability: Capability.tts, connectionId: connectionId)
        } catch {
            logger.warning("TTS handshake failed", metadata: [
                "provider": .string(snapshot.id.uuidString),
                "connection": .string(connectionId.uuidString),
                "error": .string(String(describing: error))
            ])
            await handleTtsHandshakeFailure(connectionId: connectionId, session: session, snapshot: snapshot, error: error)
        }
    }

    func handleTtsPeriodicProbeFailure(
        connectionId: UUID,
        session: TtsSession,
        snapshot: ProviderSnapshot,
        error: Error
    ) async {
        logger.warning("TTS periodic probe failed", metadata: [
            "providerID": .string(snapshot.id.uuidString),
            "error": .string(String(describing: error))
        ])

        await handleTtsHandshakeFailure(
            connectionId: connectionId,
            session: session,
            snapshot: snapshot,
            error: error
        )

        try? await ensureSession(for: Capability.tts)
    }

    func finishTtsConnectionSuccess(connectionId: UUID, session: TtsSession) async {
        guard var entry = ttsConnection, entry.connectionId == connectionId else {
            await session.teardown()
            return
        }
        entry.session = session
        entry.sessionTask = Task { session }
        ttsConnection = entry
        await performTtsHandshake(connectionId: connectionId, session: session, snapshot: entry.snapshot)
    }

    func finishTtsConnectionFailure(connectionId: UUID, snapshot: ProviderSnapshot, error: Error) async {
        guard ttsConnection?.connectionId == connectionId else { return }
        ttsConnection = nil
        await sessionStateRegistry.updateState(for: Capability.tts) { state in
            guard state.connectionId == connectionId else { return }
            state.phase = SessionPhase.failed
            state.failure = SessionFailure(
                reason: nil,
                message: error.localizedDescription,
                occurredAt: .now
            )
        }
        await schedulePeriodicProbe(for: Capability.tts, immediate: false)

        logger.error("Failed to start TTS session", metadata: [
            "providerID": .string(snapshot.id.uuidString)
        ])
    }

    func handleTtsHandshakeFailure(
        connectionId: UUID,
        session: TtsSession,
        snapshot: ProviderSnapshot,
        error: Error
    ) async {
        guard ttsConnection?.connectionId == connectionId else {
            await session.teardown()
            return
        }
        ttsConnection = nil
        await session.teardown()
        await sessionStateRegistry.updateState(for: Capability.tts) { state in
            guard state.connectionId == connectionId else { return }
            state.phase = SessionPhase.failed
            state.failure = SessionFailure(
                reason: .networkLost,
                message: error.localizedDescription,
                occurredAt: .now
            )
        }
        await schedulePeriodicProbe(for: Capability.tts, immediate: false)
        logger.error("Failed to establish TTS session handshake", metadata: [
            "providerID": .string(snapshot.id.uuidString)
        ])
    }

    func teardownTtsConnection(
        reason: SessionDisconnectReason,
        transitioningToNewProvider: Bool = false
    ) async {
        guard let entry = ttsConnection else { return }
        await self.awaitLeaseBarrier(capability: Capability.tts, connectionId: entry.connectionId)
        ttsConnection = nil
        let connectionId = entry.connectionId
        let shouldAwaitHooks = reason != .networkLost
        if shouldAwaitHooks {
            disconnectingTtsConnections[connectionId] = entry
        }
        if reason == .networkLost {
            await self.schedulePeriodicProbe(for: Capability.tts, immediate: false)
        } else if transitioningToNewProvider == false {
            periodicProbeTasks[Capability.tts]?.cancel()
            periodicProbeTasks.removeValue(forKey: Capability.tts)
        }
        await sessionStateRegistry.updateState(for: Capability.tts) { state in
            guard state.connectionId == connectionId else { return }
            state.phase = SessionPhase.disconnecting
            state.failure = nil
        }
        if shouldAwaitHooks {
            await sessionStateRegistry.runBeforeDisconnectHooks(
                capability: Capability.tts,
                connectionId: connectionId,
                reason: reason
            )
            disconnectingTtsConnections.removeValue(forKey: connectionId)
        } else {
            await sessionStateRegistry.clearDisconnectHooks(capability: Capability.tts, connectionId: connectionId)
        }
        emitEvent(CapabilitySessionRegistryEvent.willDisconnect(
            capability: Capability.tts,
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
            await sessionStateRegistry.updateState(for: Capability.tts) { state in
                guard state.connectionId == connectionId else { return }
                state.phase = SessionPhase.idle
                state.connectionId = nil
                state.provider = nil
                state.failure = nil
            }
            emitEvent(CapabilitySessionRegistryEvent.activeProviderChanged(capability: Capability.tts, provider: nil))
        }
    }
}

private extension CapabilitySessionRegistry {
    func waitForTtsVoiceList(
        stream: AsyncStream<TtsSessionEvent>,
        requestID: UUID
    ) async throws -> [TTSVoice] {
        var iterator = stream.makeAsyncIterator()
        while let event = await iterator.next() {
            try Task.checkCancellation()
            switch event {
            case let .voiceListResponse(response):
                guard response.requestID == requestID else { continue }
                return response.voices

            case let .error(error):
                throw ProviderError.operationFailed(error.message)

            case let .disconnected(disconnection):
                if disconnection.willRetry { continue }
                throw ProviderError.operationFailed(
                    disconnection.reason ?? "TTS capability disconnected"
                )

            case .connected:
                continue
            }
        }
        throw ProviderError.operationFailed("Voice list response missing")
    }
}
