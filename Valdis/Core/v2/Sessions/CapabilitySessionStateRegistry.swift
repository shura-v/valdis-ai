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

    private struct HookEntry: Sendable {
        var token: DisconnectHookToken
        var action: @Sendable () async -> Void
    }

    private typealias ConnectionHooks = [UUID: HookEntry]

    private var states: [Capability: SessionState]
    private var eventObservers: [UUID: EventObserver] = [:]
    private var stateObservers: [UUID: StateObserver] = [:]
    private var disconnectHooks: [Capability: [UUID: ConnectionHooks]] = [:]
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

    @discardableResult
    func updateState(
        for capability: Capability,
        mutation: @Sendable (inout SessionState) -> Void
    ) -> SessionState {
        var state = currentState(for: capability)
        let previous = state
        mutation(&state)
        let providerChanged = previous.provider?.id != state.provider?.id
        if providerChanged {
            state.inventory = []
        }
        state.lastTransitionAt = .now
        states[capability] = state
        if capability == .tts {
            logger.debug(
                "TTS state updated",
                metadata: [
                    "phase.prev": .string(previous.phase.rawValue),
                    "phase.new": .string(state.phase.rawValue),
                    "provider": .string((state.provider?.id ?? IdGenerator.null).uuidString),
                    "connection": .string((state.connectionId ?? IdGenerator.null).uuidString),
                    "failure": .string(state.failure?.displayMessage ?? "nil")
                ]
            )
        }
        publish(.stateChanged(state))
        publishState(state, for: capability)
        return state
    }

    func clear(capability: Capability) {
        _ = updateState(for: capability) { state in
            state.connectionId = nil
            state.provider = nil
            state.phase = .idle
            state.failure = nil
            state.inventory = []
        }
        disconnectHooks[capability] = nil
    }

    func addBeforeDisconnectHook(
        capability: Capability,
        action: @Sendable @escaping () async -> Void
    ) -> DisconnectHookToken? {
        let state = currentState(for: capability)
        guard let connectionId = state.connectionId else { return nil }

        let token = DisconnectHookToken(
            capability: capability,
            connectionId: connectionId,
            hookId: UUID()
        )
        let entry = HookEntry(token: token, action: action)
        insertHook(entry, for: token)
        return token
    }

    func removeBeforeDisconnectHook(_ token: DisconnectHookToken) {
        removeHook(token)
    }

    func clearDisconnectHooks(capability: Capability, connectionId: UUID) {
        _ = takeHooks(capability: capability, connectionId: connectionId)
    }
}

extension CapabilitySessionStateRegistry {
    func runBeforeDisconnectHooks(
        capability: Capability,
        connectionId: UUID,
        reason: SessionDisconnectReason
    ) async {
        let hooks = takeHooks(capability: capability, connectionId: connectionId)
        guard hooks.isEmpty == false else { return }

        let tasks = hooks.map { hook in
            Task {
                let context = DisconnectContext(token: hook.token, reason: reason)
                await CapabilitySessionDisconnectContext.$current.withValue(context) {
                    await hook.action()
                }
            }
        }

        for task in tasks {
            await task.value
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
            connectionId: nil,
            provider: nil,
            phase: .idle,
            lastTransitionAt: .now,
            failure: nil,
            inventory: []
        )
    }

    private func insertHook(_ entry: HookEntry, for token: DisconnectHookToken) {
        var capabilityHooks = disconnectHooks[token.capability] ?? [:]
        var connectionHooks = capabilityHooks[token.connectionId] ?? [:]
        connectionHooks[token.hookId] = entry
        capabilityHooks[token.connectionId] = connectionHooks
        disconnectHooks[token.capability] = capabilityHooks
    }

    private func removeHook(_ token: DisconnectHookToken) {
        guard var capabilityHooks = disconnectHooks[token.capability] else { return }
        guard var connectionHooks = capabilityHooks[token.connectionId] else { return }
        connectionHooks.removeValue(forKey: token.hookId)
        if connectionHooks.isEmpty {
            capabilityHooks.removeValue(forKey: token.connectionId)
        } else {
            capabilityHooks[token.connectionId] = connectionHooks
        }
        if capabilityHooks.isEmpty {
            disconnectHooks.removeValue(forKey: token.capability)
        } else {
            disconnectHooks[token.capability] = capabilityHooks
        }
    }

    private func takeHooks(capability: Capability, connectionId: UUID) -> [HookEntry] {
        guard var capabilityHooks = disconnectHooks[capability] else { return [] }
        guard let connectionHooks = capabilityHooks.removeValue(forKey: connectionId) else {
            return []
        }
        if capabilityHooks.isEmpty {
            disconnectHooks.removeValue(forKey: capability)
        } else {
            disconnectHooks[capability] = capabilityHooks
        }
        return Array(connectionHooks.values)
    }

}
