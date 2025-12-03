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
        observationTask = Task {
            await observeHistorySession()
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

        let isConnected = state.phase == .connected && state.provider != nil
        await updateSessionState(state)

        isHistorySessionConnected = isConnected
        hasObservedSessionState = true
        if isConnected {
            await updateActiveTransport()
            await unblockBlockedConversations()
        } else {
            activeTransport = nil
        }

    }

    func updateSessionState(_ newState: SessionState?) async {
        latestSessionState = newState
    }

    func updateObservationCompletion() async {
        hasObservationStreamCompleted = true
    }

    func updateActiveTransport() async {
        let expectedProviderId = latestSessionState?.provider?.id
        await capabilitySessions.withHistorySession { [weak self] session in
            guard let self else { return }
            await self.updateTransportIfCurrent(
                expectedProviderId: expectedProviderId,
                transport: session.transport
            )
        }
    }

    func storeActiveTransport(_ transport: (any TransportConnection)?) {
        activeTransport = transport
    }

    private func updateTransportIfCurrent(
        expectedProviderId: UUID?,
        transport: (any TransportConnection)?
    ) {
        guard expectedProviderId == latestSessionState?.provider?.id else { return }
        storeActiveTransport(transport)
    }
}
