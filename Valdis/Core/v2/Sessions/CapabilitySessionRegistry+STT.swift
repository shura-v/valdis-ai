import Foundation

extension CapabilitySessionRegistry {
    func sessionForStt() async -> SttSession? {
        guard let entry = sttConnection else { return nil }
        return await resolveSession(from: entry)
    }

    func ensureSttConnection(snapshot: ProviderSnapshot?) async throws {
        if let snapshot {
            if let current = sttConnection, current.snapshot == snapshot {
                return
            }
            await teardownSttConnection(reason: .selectionChanged, transitioningToNewProvider: true)
            await startSttConnection(snapshot: snapshot)
        } else {
            await teardownSttConnection(reason: .selectionChanged)
        }
    }

    func startSttConnection(snapshot: ProviderSnapshot) async {
        emitEvent(.activeProviderChanged(capability: .stt, provider: snapshot))
        await sessionStateRegistry.updateState(for: .stt) { state in
            state.provider = snapshot
            state.phase = .connecting
            state.failure = nil
            state.inventory = []
            state.selectedResourceHealth = nil
            state.catalogFailure = nil
            state.supportedLanguages = nil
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

        let connectionID = UUID()
        sttConnection = ConnectionEntry(
            id: connectionID,
            snapshot: snapshot,
            sessionTask: task,
            session: nil
        )

        Task {
            do {
                let session = try await task.value
                await self.finishSttConnectionSuccess(session: session)
            } catch {
                await self.finishSttConnectionFailure(
                    snapshot: snapshot,
                    connectionID: connectionID,
                    error: error
                )
            }
        }
    }

    func performSttHandshake(
        session: SttSession,
        snapshot: ProviderSnapshot,
        connectionEntry: ConnectionEntry<SttSession>? = nil
    ) async {
        let expectedEntry = connectionEntry ?? sttConnection

        do {
            let resourceID = try selectedSttResourceID()
            let health = try await session.health(resourceID: resourceID)
            guard isCurrentEntry(
                expectedEntry,
                matching: session,
                snapshot: snapshot
            ), isSelectedSttResource(resourceID) else {
                logger.debug(
                    "STT handshake result ignored for stale session",
                    metadata: ["providerID": .string(snapshot.id.uuidString)]
                )
                return
            }

            await applySttHealth(
                health,
                resourceID: resourceID,
                session: session,
                snapshot: snapshot
            )
        } catch {
            await handleSttHandshakeFailure(
                session: session,
                snapshot: snapshot,
                error: error,
                connectionEntry: expectedEntry
            )
        }
    }

    func performSttCatalogRefresh(
        session: SttSession,
        snapshot: ProviderSnapshot,
        connectionEntry: ConnectionEntry<SttSession>? = nil
    ) async {
        let expectedEntry = connectionEntry ?? sttConnection
        let requestID = UUID()
        let stream = await session.events()
        let supportTask = Task<STTModelSupport, Error> {
            try await self.waitForSttModelSupport(stream: stream, requestID: requestID)
        }
        defer { supportTask.cancel() }

        do {
            try await session.listModels(SttModelListRequest(requestID: requestID))
            let support = try await supportTask.value
            guard isCurrentEntry(
                expectedEntry,
                matching: session,
                snapshot: snapshot
            ) else {
                logger.debug(
                    "STT catalog result ignored for stale session",
                    metadata: ["providerID": .string(snapshot.id.uuidString)]
                )
                return
            }

            let catalogInventory = support.supportedModels.map {
                CapabilityInventoryItem.sttModel(
                    id: $0,
                    isDefault: $0 == support.defaultModel
                )
            }
            let selectedResourceID = (selectionRecords[.stt] ?? nil)?.resourceID.nonEmpty
            await sessionStateRegistry.updateState(for: .stt) { state in
                var inventory = catalogInventory
                if state.selectedResourceHealth == .ready,
                   let selectedResourceID,
                   inventory.contains(where: {
                       $0.capability == .stt && $0.id == selectedResourceID
                   }) == false {
                    inventory.insert(
                        .sttModel(id: selectedResourceID, isDefault: false),
                        at: 0
                    )
                }
                state.inventory = inventory
                state.catalogFailure = nil
                state.supportedLanguages = session.supportedLanguages()
            }
        } catch {
            guard isCurrentEntry(
                expectedEntry,
                matching: session,
                snapshot: snapshot
            ) else { return }

            let appError = transportBoundaryAppError(for: error, snapshot: snapshot)
            let selectedResourceID = (selectionRecords[.stt] ?? nil)?.resourceID.nonEmpty
            await sessionStateRegistry.updateState(for: .stt) { state in
                if state.selectedResourceHealth == .ready, let selectedResourceID {
                    state.inventory = [
                        .sttModel(id: selectedResourceID, isDefault: false)
                    ]
                } else {
                    state.inventory = []
                }
                state.catalogFailure = appError
            }
            logger.warning(
                "STT catalog refresh failed",
                metadata: [
                    "providerID": .string(snapshot.id.uuidString),
                    "error": .string(String(describing: error))
                ]
            )
        }
    }

    func selectedSttResourceID() throws -> String {
        guard let record = selectionRecords[.stt] ?? nil,
              let resourceID = record.resourceID.nonEmpty
        else {
            throw AppError(code: .stt(.modelNotPrepared))
        }
        return resourceID
    }

    func isSelectedSttResource(_ resourceID: String) -> Bool {
        (selectionRecords[.stt] ?? nil)?.resourceID.nonEmpty == resourceID
    }

    func handleSttPeriodicProbeFailure(
        session: SttSession,
        snapshot: ProviderSnapshot,
        error: Error,
        connectionEntry: ConnectionEntry<SttSession>? = nil
    ) async {
        let expectedEntry = connectionEntry ?? sttConnection
        guard isCurrentEntry(
            expectedEntry,
            matching: session,
            snapshot: snapshot
        ) else {
            logger.debug(
                "STT periodic probe failure ignored for stale session",
                metadata: [
                    "providerID": .string(snapshot.id.uuidString),
                    "error": .string(String(describing: error))
                ]
            )
            await session.teardown()
            return
        }
        logger.warning("STT periodic health failed", metadata: [
            "providerID": .string(snapshot.id.uuidString),
            "error": .string(String(describing: error))
        ])

        await handleSttHandshakeFailure(
            session: session,
            snapshot: snapshot,
            error: error,
            connectionEntry: expectedEntry
        )
    }

    func finishSttConnectionSuccess(session: SttSession) async {
        guard var entry = sttConnection else {
            await session.teardown()
            return
        }
        entry.session = session
        entry.sessionTask = Task { session }
        sttConnection = entry
        await performSttHandshake(
            session: session,
            snapshot: entry.snapshot,
            connectionEntry: entry
        )
    }

    func finishSttConnectionFailure(
        snapshot: ProviderSnapshot,
        connectionID: UUID,
        error: Error
    ) async {
        guard let entry = sttConnection,
              entry.id == connectionID
        else { return }
        sttConnection = nil
        let appError = transportBoundaryAppError(for: error, snapshot: snapshot)
        let rawMessage = rawErrorMessage(from: error)
        await sessionStateRegistry.updateState(for: .stt) { state in
            state.phase = .failed
            state.failure = SessionFailure(
                reason: nil,
                message: rawMessage,
                occurredAt: .now,
                appError: appError
            )
        }
        await schedulePeriodicProbe(for: .stt, immediate: false)

        logger.error("Failed to start STT session", metadata: [
            "providerID": .string(snapshot.id.uuidString)
        ])
    }

    func handleSttHandshakeFailure(
        session: SttSession,
        snapshot: ProviderSnapshot,
        error: Error,
        connectionEntry: ConnectionEntry<SttSession>? = nil
    ) async {
        let expectedEntry = connectionEntry ?? sttConnection
        guard isCurrentEntry(
            expectedEntry,
            matching: session,
            snapshot: snapshot
        ) else {
            logger.debug(
                "STT handshake failure ignored for stale session",
                metadata: [
                    "providerID": .string(snapshot.id.uuidString),
                    "error": .string(String(describing: error))
                ]
            )
            await session.teardown()
            return
        }
        let appError = transportBoundaryAppError(for: error, snapshot: snapshot)
        let rawMessage = rawErrorMessage(from: error)
        await sessionStateRegistry.updateState(for: .stt) { state in
            state.phase = .failed
            state.selectedResourceHealth = nil
            state.failure = SessionFailure(
                reason: nil,
                message: rawMessage,
                occurredAt: .now,
                appError: appError
            )
        }
        await schedulePeriodicProbe(for: .stt, immediate: false)
        logger.error("Failed to establish STT session handshake", metadata: [
            "providerID": .string(snapshot.id.uuidString)
        ])
    }

    func teardownSttConnection(
        reason: SessionDisconnectReason,
        transitioningToNewProvider: Bool = false
    ) async {
        guard let entry = sttConnection else { return }
        sttConnection = nil
        if reason == .networkLost {
            await schedulePeriodicProbe(for: .stt, immediate: false)
        } else if transitioningToNewProvider == false {
            periodicProbeTasks[.stt]?.cancel()
            periodicProbeTasks.removeValue(forKey: .stt)
        }
        await sessionStateRegistry.updateState(for: .stt) { state in
            state.phase = .disconnecting
            state.failure = SessionFailure(
                reason: reason,
                message: nil,
                occurredAt: .now,
                appError: nil
            )
        }
        emitEvent(.willDisconnect(
            capability: .stt,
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
            await sessionStateRegistry.updateState(for: .stt) { state in
                state.phase = .idle
                state.provider = nil
                state.failure = nil
                state.inventory = []
                state.selectedResourceHealth = nil
                state.catalogFailure = nil
                state.supportedLanguages = nil
            }
            emitEvent(.activeProviderChanged(capability: .stt, provider: nil))
        }
    }
}

extension CapabilitySessionRegistry {
    func applySttHealth(
        _ health: SttResourceHealth,
        resourceID: String,
        session: SttSession,
        snapshot: ProviderSnapshot
    ) async {
        await sessionStateRegistry.updateState(for: .stt) { state in
            state.selectedResourceHealth = health
            state.supportedLanguages = session.supportedLanguages()
            if health == .ready,
               state.inventory.contains(where: {
                   $0.capability == .stt && $0.id == resourceID
               }) == false {
                state.inventory.insert(
                    .sttModel(id: resourceID, isDefault: false),
                    at: 0
                )
            }
        }

        switch health {
        case .ready:
            await markConnectionReady(capability: .stt)

        case .requiresProvisioning:
            await markSttResourceNotReady(
                AppError(code: .stt(.modelNotInstalled))
            )

        case .unavailable:
            await markSttResourceNotReady(
                AppError(
                    code: .stt(.modelUnavailable),
                    details: AppErrorDetails([
                        "resource_id": resourceID,
                        "provider_kind": snapshot.kind.rawValue
                    ])
                )
            )
        }
    }

    func markSttResourceNotReady(_ appError: AppError) async {
        await sessionStateRegistry.updateState(for: .stt) { state in
            state.phase = .failed
            state.failure = SessionFailure(
                reason: nil,
                message: nil,
                occurredAt: .now,
                appError: appError
            )
        }
        await schedulePeriodicProbe(for: .stt, immediate: false)
    }

    func waitForSttModelSupport(
        stream: AsyncStream<SttSessionEvent>,
        requestID: UUID
    ) async throws -> STTModelSupport {
        var iterator = stream.makeAsyncIterator()
        while let event = await iterator.next() {
            try Task.checkCancellation()
            switch event {
            case let .modelSupportResponse(response):
                guard response.requestID == requestID else { continue }
                return response.support

            case let .error(error):
                throw AppError(
                    code: .stt(.modelSupportUnavailable),
                    details: AppErrorDetails([
                        "stt_error": "model_support_error",
                        "provider_reason": error.message
                    ])
                )

            case let .disconnected(disconnection):
                if disconnection.willRetry { continue }
                throw AppError(
                    code: .stt(.modelSupportUnavailable),
                    details: AppErrorDetails([
                        "stt_error": "model_support_disconnected",
                        "provider_reason": disconnection.reason ?? "STT capability disconnected"
                    ])
                )

            case .connected:
                continue

            case .transcription:
                continue
            }
        }
        throw AppError(
            code: .stt(.modelSupportUnavailable),
            details: AppErrorDetails([
                "stt_error": "model_support_missing"
            ])
        )
    }
}
