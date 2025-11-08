import Foundation
import Logging

extension CapabilitySessionRegistry {
    // Всё, что ниже — особый ад для history,
    // потому что она живёт на LLM и прикидывается отдельной капабилой.

    func ensureHistoryConnection(_ selectionSnapshot: ProviderSnapshot?) async {
        guard let configuration = resolveHistoryConfiguration(selectionSnapshot: selectionSnapshot) else {
            await teardownHistoryConnection(reason: .selectionChanged)
            return
        }

        let plan = makeHistoryConnectionPlan(configuration: configuration)

        if var current = historyConnection, current.snapshot == plan.snapshot {
            if current.connectionId != plan.connectionId {
                await teardownHistoryConnection(reason: .selectionChanged, transitioningToNewProvider: true)
                await startHistoryConnection(plan: plan)
                return
            }

            if current.requiresConnection != plan.requiresConnection {
                await teardownHistoryConnection(reason: .selectionChanged, transitioningToNewProvider: true)
                await startHistoryConnection(plan: plan)
                return
            }

            if current.snapshot != plan.snapshot {
                current.snapshot = plan.snapshot
                historyConnection = current
            }

            publishHistoryProviderChanged(plan.snapshot)

            await updateState(for: .history) { state in
                state.provider = plan.snapshot
                state.connectionId = plan.stateConnectionId
                if plan.requiresConnection == false {
                    state.phase = .connected
                }
                state.failure = nil
            }
            return
        }

        if historyConnection != nil {
            await teardownHistoryConnection(reason: .selectionChanged, transitioningToNewProvider: true)
        }

        await startHistoryConnection(plan: plan)
    }

    func teardownHistoryConnection(
        reason: SessionDisconnectReason,
        transitioningToNewProvider: Bool = false
    ) async {
        guard let entry = historyConnection else {
            if transitioningToNewProvider == false, historySelectionSnapshot != nil {
                publishHistoryProviderChanged(nil)
                await updateState(for: .history) { state in
                    state.connectionId = nil
                    state.provider = nil
                    state.phase = .idle
                    state.failure = nil
                }
            }
            return
        }

        historyConnection = nil
        let connectionId = entry.connectionId
        let requiresConnection = entry.requiresConnection
        let shouldAwaitHooks = requiresConnection && reason != .networkLost

        if shouldAwaitHooks {
            disconnectingHistoryConnections[connectionId] = entry
        }

        if requiresConnection {
            await updateState(for: .history) { state in
                if state.connectionId == connectionId {
                    state.phase = .disconnecting
                    state.failure = nil
                }
            }
        }

        if shouldAwaitHooks {
            await sessionStateRegistry.runBeforeDisconnectHooks(
                capability: .history,
                connectionId: connectionId,
                reason: reason
            )
            disconnectingHistoryConnections.removeValue(forKey: connectionId)
        } else if requiresConnection {
            await sessionStateRegistry.clearDisconnectHooks(capability: .history, connectionId: connectionId)
        }

        if requiresConnection {
            emitEvent(
                .willDisconnect(
                    capability: .history,
                    provider: entry.snapshot,
                    reason: reason
                )
            )
        }

        entry.sessionTask.cancel()
        if let session = entry.session {
            await session.teardown()
        } else if let session = try? await entry.sessionTask.value {
            await session.teardown()
        }

        if transitioningToNewProvider == false {
            publishHistoryProviderChanged(nil)
            await updateState(for: .history) { state in
                if state.connectionId == connectionId {
                    state.connectionId = nil
                }
                state.phase = .idle
                state.provider = nil
                state.failure = nil
            }
        } else if requiresConnection {
            await updateState(for: .history) { state in
                if state.connectionId == connectionId {
                    state.connectionId = nil
                }
            }

            if connectionId == entry.connectionId, let snapshot = selection.history {
                publishHistoryProviderChanged(snapshot)
            }
        }
    }

    func resolveHistoryConfiguration(selectionSnapshot: ProviderSnapshot?) -> HistoryConfiguration? {
        if let snapshot = selectionSnapshot {
            let normalized = normalizeHistorySnapshot(snapshot)
            if normalized.connectionType == .serverBacked, normalized.hasConfiguredEndpoint == false {
                logger.info(
                    "Skipping history connection: provider has no endpoint",
                    metadata: ["providerID": .string(normalized.id.uuidString)]
                )
                return nil
            }
            return HistoryConfiguration(
                snapshot: normalized,
                shareWithLlm: shouldShareHistoryWithLlm(snapshot: normalized),
                isNoop: normalized.requiresConnection == false
            )
        }

        guard let llmSnapshot = selection.llm else { return nil }
        guard llmSnapshot.requiresRealtime else { return nil }
        guard llmSnapshot.hasConfiguredEndpoint else {
            logger.info("Skipping derived history connection: LLM has no endpoint")
            return nil
        }
        return HistoryConfiguration(
            snapshot: deriveHistorySnapshot(from: llmSnapshot),
            shareWithLlm: true,
            isNoop: llmSnapshot.requiresRealtime == false
        )
    }

    func makeHistoryConnectionPlan(configuration: HistoryConfiguration) -> HistoryConnectionPlan {
        var usesSharedConnection = false
        var connectionId: UUID

        let requiresConnection: Bool
        if configuration.isNoop {
            requiresConnection = false
        } else if configuration.snapshot.connectionType == .serverBacked,
            configuration.snapshot.hasConfiguredEndpoint == false
        {
            requiresConnection = false
        } else {
            requiresConnection = configuration.snapshot.requiresConnection
        }

        if requiresConnection {
            if configuration.shareWithLlm, let llmConnection {
                connectionId = llmConnection.connectionId
                usesSharedConnection = true
            } else if let current = historyConnection, current.snapshot == configuration.snapshot {
                connectionId = current.connectionId
            } else {
                connectionId = UUID()
            }
        } else if let current = historyConnection, current.snapshot == configuration.snapshot {
            connectionId = current.connectionId
        } else {
            connectionId = UUID()
        }

        let stateConnectionId = requiresConnection ? connectionId : nil

        return HistoryConnectionPlan(
            snapshot: configuration.snapshot,
            connectionId: connectionId,
            stateConnectionId: stateConnectionId,
            usesSharedConnection: usesSharedConnection,
            requiresConnection: requiresConnection
        )
    }

    func startHistoryConnection(plan: HistoryConnectionPlan) async {
        publishHistoryProviderChanged(plan.snapshot)

        guard plan.requiresConnection else {
            logger.info(
                "History provider does not require connection; marking as noop",
                metadata: ["providerID": .string(plan.snapshot.id.uuidString)]
            )
            historyConnection = nil
            await updateState(for: .history) { state in
                state.provider = plan.snapshot
                state.connectionId = nil
                state.phase = .noop
                state.failure = nil
            }
            return
        }

        await updateState(for: .history) { state in
            state.provider = plan.snapshot
            state.connectionId = plan.stateConnectionId
            state.phase = .connecting
            state.failure = nil
        }

        let historyFactory = self.historyFactory
        if plan.usesSharedConnection {
            logger.info(
                "Sharing LLM transport with history session",
                metadata: ["providerID": .string(plan.snapshot.id.uuidString)]
            )
        } else {
            logger.info(
                "Starting dedicated history connection",
                metadata: ["providerID": .string(plan.snapshot.id.uuidString)]
            )
        }
        let task = Task<HistorySession, Error> {
            if plan.usesSharedConnection {
                let transport = await self.sharedTransportForHistory(connectionId: plan.connectionId)
                return HistorySession(
                    mode: .sharedWithLlm,
                    transport: transport
                )
            }
            return try await historyFactory.make(plan.snapshot)
        }

        historyConnection = HistoryConnectionEntry(
            snapshot: plan.snapshot,
            connectionId: plan.connectionId,
            requiresConnection: plan.requiresConnection,
            sessionTask: task,
            session: nil
        )

        Task {
            do {
                let session = try await task.value
                let mode: HistorySession.Mode = {
                    if plan.requiresConnection {
                        return plan.usesSharedConnection ? .sharedWithLlm : .dedicated
                    }
                    return .noop
                }()
                let configuredSession = session.withMode(mode)
                await self.finishHistoryConnectionSuccess(
                    connectionId: plan.connectionId,
                    plan: plan,
                    session: configuredSession
                )
            } catch {
                await self.finishHistoryConnectionFailure(
                    connectionId: plan.connectionId,
                    snapshot: plan.snapshot,
                    error: error
                )
            }
        }
    }

    func finishHistoryConnectionSuccess(
        connectionId: UUID,
        plan: HistoryConnectionPlan,
        session: HistorySession
    ) async {
        guard var entry = historyConnection, entry.connectionId == connectionId else {
            await session.teardown()
            return
        }
        entry.session = session
        entry.sessionTask = Task { session }
        historyConnection = entry

        if plan.requiresConnection {
            await markConnectionReady(capability: .history, connectionId: connectionId)
        } else {
            await updateState(for: .history) { state in
                state.provider = plan.snapshot
                state.connectionId = plan.stateConnectionId
                state.phase = .connected
                state.failure = nil
            }
        }
    }

    func finishHistoryConnectionFailure(
        connectionId: UUID,
        snapshot: ProviderSnapshot,
        error: Error
    ) async {
        guard let entry = historyConnection, entry.connectionId == connectionId else { return }
        historyConnection = nil

        await updateState(for: .history) { state in
            guard state.connectionId == connectionId else { return }
            state.phase = .failed
            state.failure = SessionFailure(
                reason: nil,
                message: error.localizedDescription,
                occurredAt: .now
            )
        }

        publishHistoryProviderChanged(nil)

        logger.error("Failed to start History session", metadata: [
            "providerID": .string(snapshot.id.uuidString)
        ])
    }

    func normalizeHistorySnapshot(_ snapshot: ProviderSnapshot) -> ProviderSnapshot {
        guard snapshot.capability != .history else { return snapshot }
        return ProviderSnapshot(
            id: snapshot.id,
            capability: .history,
            kind: snapshot.kind,
            label: snapshot.label,
            baseURL: snapshot.baseURL,
            authKind: snapshot.authKind,
            keychainRef: snapshot.keychainRef,
            updatedAt: snapshot.updatedAt
        )
    }

    func deriveHistorySnapshot(from llmSnapshot: ProviderSnapshot) -> ProviderSnapshot {
        ProviderSnapshot(
            id: llmSnapshot.id,
            capability: .history,
            kind: llmSnapshot.kind,
            label: llmSnapshot.label,
            baseURL: llmSnapshot.baseURL,
            authKind: llmSnapshot.authKind,
            keychainRef: llmSnapshot.keychainRef,
            updatedAt: llmSnapshot.updatedAt
        )
    }

    func shouldShareHistoryWithLlm(snapshot: ProviderSnapshot) -> Bool {
        guard snapshot.requiresConnection else { return false }
        guard snapshot.hasConfiguredEndpoint else { return false }
        guard let llmSnapshot = selection.llm else { return false }
        guard llmSnapshot.requiresRealtime else { return false }
        guard llmSnapshot.hasConfiguredEndpoint else { return false }
        return llmSnapshot.id == snapshot.id
    }

    func publishHistoryProviderChanged(_ snapshot: ProviderSnapshot?) {
        if historySelectionSnapshot != snapshot {
            historySelectionSnapshot = snapshot
            emitEvent(.activeProviderChanged(capability: .history, provider: snapshot))
        } else {
            historySelectionSnapshot = snapshot
        }
    }

    func sessionForHistory(connectionId: UUID?) async -> HistorySession? {
        if let connectionId {
            if let entry = disconnectingHistoryConnections[connectionId] {
                return await resolveHistorySession(from: entry)
            }
            if let entry = historyConnection, entry.connectionId == connectionId {
                return await resolveHistorySession(from: entry)
            }
            return nil
        }

        if let entry = historyConnection {
            return await resolveHistorySession(from: entry)
        }

        return nil
    }

    func sharedTransportForHistory(connectionId: UUID) async -> (any TransportConnection)? {
        guard let entry = llmConnection, entry.connectionId == connectionId else { return nil }
        guard let session = await resolveSession(from: entry) else { return nil }
        return await session.transportConnection()
    }
}
