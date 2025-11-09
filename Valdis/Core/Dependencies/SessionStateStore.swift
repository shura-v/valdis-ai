import Combine
import Foundation

@MainActor
final class SessionStateStore: ObservableObject {
    @Published private(set) var states: [Capability: SessionState]

    private let registry: CapabilitySessionStateRegistry
    private var tasks: [Capability: Task<Void, Never>] = [:]

    init(registry: CapabilitySessionStateRegistry) {
        self.registry = registry
        self.states = CapabilitySetupDefaults.makeStates()
    }

    func state(for capability: Capability) -> SessionState {
        states[capability] ?? CapabilitySetupDefaults.makeState(capability: capability)
    }

    func start(capability: Capability) {
        guard tasks[capability] == nil else { return }
        tasks[capability] = Task { [weak self] in
            guard let self else { return }
            let stream = await registry.observe(capability: capability)
            for await state in stream {
                await MainActor.run {
                    self.states[capability] = state
                }
            }
        }
    }

}

private enum CapabilitySetupDefaults {
    static func makeStates() -> [Capability: SessionState] {
        Capability.allCases.reduce(into: [:]) { result, capability in
            result[capability] = makeState(capability: capability)
        }
    }

    static func makeState(capability: Capability) -> SessionState {
        SessionState(
            capability: capability,
            connectionId: nil,
            provider: nil,
            phase: .idle,
            lastTransitionAt: .now,
            failure: nil
        )
    }
}
