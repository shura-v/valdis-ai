import Foundation

actor SessionRegistry {
    private var states: [Capability: SessionState]
    private var observers: [UUID: AsyncStream<SessionEvent>.Continuation] = [:]

    init(initialStates: [Capability: SessionState] = SessionRegistry.makeDefaultStates()) {
        self.states = initialStates
    }

    func observe() -> AsyncStream<SessionEvent> {
        AsyncStream { continuation in
            let id = UUID()
            continuation.onTermination = { _ in
                Task { await self.removeObserver(id: id) }
            }
            Task { self.addObserver(id: id, continuation: continuation) }
        }
    }

    func state(for capability: Capability) -> SessionState {
        states[capability] ?? SessionRegistry.makeDefaultState(capability: capability)
    }

    @discardableResult
    func updateState(
        for capability: Capability,
        mutation: @Sendable (inout SessionState) -> Void
    ) -> SessionState {
        var state = state(for: capability)
        mutation(&state)
        state.revision &+= 1
        state.lastTransitionAt = .now
        states[capability] = state
        publish(.stateChanged(state))
        return state
    }

    func publishWillDisconnect(
        capability: Capability,
        connectionId: UUID,
        reason: SessionDisconnectReason
    ) {
        publish(.willDisconnect(capability: capability, connectionId: connectionId, reason: reason))
    }

    func clear(capability: Capability) {
        states[capability] = SessionRegistry.makeDefaultState(capability: capability)
    }
}

private extension SessionRegistry {
    func addObserver(
        id: UUID,
        continuation: AsyncStream<SessionEvent>.Continuation
    ) {
        observers[id] = continuation
        for capability in Capability.allCases {
            continuation.yield(.stateChanged(state(for: capability)))
        }
    }

    func removeObserver(id: UUID) {
        observers.removeValue(forKey: id)
    }

    func publish(_ event: SessionEvent) {
        for continuation in observers.values {
            continuation.yield(event)
        }
    }

    static func makeDefaultStates() -> [Capability: SessionState] {
        Capability.allCases.reduce(into: [:]) { result, capability in
            result[capability] = makeDefaultState(capability: capability)
        }
    }

    static func makeDefaultState(capability: Capability) -> SessionState {
        SessionState(
            capability: capability,
            connectionId: nil,
            provider: nil,
            phase: .idle,
            revision: 0,
            lastTransitionAt: .now,
            failure: nil
        )
    }
}
