import Foundation

extension HistoryClientActor {
    func observeHistorySession() async {
        let stream = capabilitySessions.observeHistory(true)
        for await state in stream {
            guard Task.isCancelled == false else { break }
            await handleSessionStateChanged(state)
        }
        await updateObservationCompletion()
    }

    func startObservationIfNeeded() {
        guard observationTask == nil else { return }
        hasObservationStreamCompleted = false
        observationTask = Task { [weak self] in
            await self?.observeHistorySession()
        }
    }

    func awaitFirstSessionObservation() async {
        while hasObservedSessionState == false && hasObservationStreamCompleted == false {
            guard Task.isCancelled == false else { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    func handleSessionStateChanged(_ state: SessionState) async {
        guard Task.isCancelled == false else { return }

        let wasConnected = isHistorySessionConnected
        let isConnected = state.phase == .connected && state.provider != nil
        let isFirstObservation = hasObservedSessionState == false

        await updateSessionState(state)

        isHistorySessionConnected = isConnected
        hasObservedSessionState = true
        if isConnected {
            await updateActiveTransport(connectionId: state.connectionId)
        } else {
            activeTransport = nil
        }

        if isFirstObservation {
            await registerReplayCandidates()
        }

        if wasConnected && isConnected == false {
            await registerReplayCandidates()
        } else if isConnected && wasConnected == false {
            await replayPendingConversations()
        }
    }

    func updateSessionState(_ newState: SessionState?) async {
        latestSessionState = newState
    }

    func updateObservationCompletion() async {
        hasObservationStreamCompleted = true
    }

    func updateActiveTransport(connectionId: UUID?) async {
        guard let connectionId else {
            storeActiveTransport(nil)
            return
        }
        await capabilitySessions.withHistorySession { [weak self] session in
            guard let self else { return }
            await self.storeTransportIfCurrent(connectionId: connectionId, transport: session.transport)
        }
    }

    func storeActiveTransport(_ transport: (any TransportConnection)?) {
        activeTransport = transport
    }

    private func storeTransportIfCurrent(connectionId: UUID, transport: (any TransportConnection)?) async {
        guard latestSessionState?.connectionId == connectionId else { return }
        storeActiveTransport(transport)
    }
}
