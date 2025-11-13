import Foundation
import Logging

actor CapabilitySessionStateRegistry {
    private struct EventObserver: Sendable {
        var continuation: AsyncStream<SessionEvent>.Continuation
    }

    private struct StateObserver: Sendable {
        var capability: Capability
        var continuation: AsyncStream<SessionState>.Continuation
    }

    private var states: [Capability: SessionState]
    private var eventObservers: [UUID: EventObserver] = [:]
    private var stateObservers: [UUID: StateObserver] = [:]
    private var connectionKeys: [Capability: UUID] = [:]
    private let logger = Logger(label: "CapabilitySessionStateRegistry")

    init(initialStates: [Capability: SessionState] = CapabilitySessionStateRegistry.makeDefaultStates()) {
        self.states = initialStates
    }

    func observe() -> AsyncStream<SessionEvent> {
        AsyncStream { continuation in
            let id = UUID()
            continuation.onTermination = { _ in
                Task { await self.removeObserver(id: id) }
            }
            Task { await self.addObserver(id: id, continuation: continuation) }
        }
    }

    func observe(capability: Capability, replayCurrent: Bool = true) -> AsyncStream<SessionState> {
        AsyncStream { continuation in
            let id = UUID()
            continuation.onTermination = { _ in
                Task { await self.removeStateObserver(id: id) }
            }
            Task { await self.addStateObserver(id: id, capability: capability, replayCurrent: replayCurrent, continuation: continuation) }
        }
    }

    func currentState(for capability: Capability) -> SessionState {
        states[capability] ?? CapabilitySessionStateRegistry.makeDefaultState(capability: capability)
    }

    func setConnectionKey(_ connectionId: UUID?, for capability: Capability) {
        if let connectionId {
            connectionKeys[capability] = connectionId
        } else {
            connectionKeys.removeValue(forKey: capability)
        }
    }

    func connectionKey(for capability: Capability) -> UUID? {
        connectionKeys[capability]
    }

    @discardableResult
    func updateState(
        for capability: Capability,
        expectConnectionId: UUID? = nil,
        mutation: @Sendable (inout SessionState) -> Void
    ) -> SessionState {
        var state = currentState(for: capability)
        if let expectConnectionId {
            guard connectionKeys[capability] == expectConnectionId else {
                return state
            }
        }
        let previous = state
        mutation(&state)
        if previous.provider?.id != state.provider?.id {
            state.inventory = []
        }
        states[capability] = state
        if capability == .tts {
            let connectionMetadata = connectionKeys[capability]?.uuidString ?? IdGenerator.null.uuidString
            logger.debug(
                "TTS state updated",
                metadata: [
                    "phase.prev": .string(previous.phase.rawValue),
                    "phase.new": .string(state.phase.rawValue),
                    "provider": .string((state.provider?.id ?? IdGenerator.null).uuidString),
                    "connection": .string(connectionMetadata),
                    "failure": .string(state.failure?.displayMessage ?? "nil")
                ]
            )
        }
        publish(.stateChanged(state))
        publishState(state, for: capability)
        return state
    }

    func clear(capability: Capability) {
        setConnectionKey(nil, for: capability)
        _ = updateState(for: capability) { state in
            state.provider = nil
            state.phase = .idle
            state.failure = nil
            state.inventory = []
        }
    }
}

private extension CapabilitySessionStateRegistry {
    func addObserver(
        id: UUID,
        continuation: AsyncStream<SessionEvent>.Continuation
    ) async {
        eventObservers[id] = EventObserver(continuation: continuation)
        for capability in Capability.allCases {
            continuation.yield(.stateChanged(currentState(for: capability)))
        }
    }

    func removeObserver(id: UUID) {
        eventObservers.removeValue(forKey: id)
    }

    func addStateObserver(
        id: UUID,
        capability: Capability,
        replayCurrent: Bool,
        continuation: AsyncStream<SessionState>.Continuation
    ) async {
        stateObservers[id] = StateObserver(capability: capability, continuation: continuation)
        if replayCurrent {
            continuation.yield(currentState(for: capability))
        }
    }

    func removeStateObserver(id: UUID) {
        stateObservers.removeValue(forKey: id)
    }

    func publish(_ event: SessionEvent) {
        for observer in eventObservers.values {
            observer.continuation.yield(event)
        }
    }

    func publishState(_ state: SessionState, for capability: Capability) {
        for observer in stateObservers.values where observer.capability == capability {
            observer.continuation.yield(state)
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
            provider: nil,
            phase: .idle,
            failure: nil,
            inventory: []
        )
    }
}
