import Combine
import ComposableArchitecture
import Foundation

@Reducer
struct SetupTabsFeature {
    @ObservableState
    struct State: Equatable {
        var selectedStep: SetupStep = .server
        var capabilityStatuses: [Capability: CapabilityValidity.Status] = [:]
    }

    enum Action: Equatable {
        case task
        case setSelected(SetupStep)
        case refreshPreferredStep
        case validityStatusesChanged([Capability: CapabilityValidity])
    }

    @Dependency(\.setupValidityStore) var setupValidityStore

    enum CancelID: Hashable {
        case setupValidity
    }

    var body: some ReducerOf<Self> {
        Reduce { state, action in
            switch action {
            case .task:
                return observeSetupValidity()

            case let .setSelected(step):
                state.selectedStep = step
                return .none

            case .refreshPreferredStep:
                enforcePreferredStep(for: &state)
                return .none

            case let .validityStatusesChanged(entries):
                let statuses = entries.mapValues(\.status)
                guard state.capabilityStatuses != statuses else { return .none }
                state.capabilityStatuses = statuses
                enforcePreferredStep(for: &state)
                return .none
            }
        }
    }
}

extension SetupTabsFeature {
    func observeSetupValidity() -> Effect<Action> {
        .run { @MainActor [setupValidityStore] send in
            let store = setupValidityStore()
            var previous = store.withState(\.statuses)
            send(.validityStatusesChanged(previous))
            for await state in AsyncPublisher(store.publisher) {
                guard Task.isCancelled == false else { break }
                if state.statuses != previous {
                    previous = state.statuses
                    send(.validityStatusesChanged(state.statuses))
                }
            }
        }
        .cancellable(id: CancelID.setupValidity, cancelInFlight: true)
    }

    static func preferredStep(
        steps: [SetupStep],
        statuses: [Capability: CapabilityValidity.Status],
        fallback: SetupStep
    ) -> SetupStep {
        for step in steps {
            guard let capability = step.capability else { continue }
            let status = statuses[capability]
            if status?.isValidStatus != true {
                return step
            }
        }

        if steps.contains(fallback) {
            return fallback
        }

        return steps.first ?? fallback
    }

    func enforcePreferredStep(for state: inout State) {
        let steps = SetupStep.ordered()
        guard let first = steps.first else { return }
        let fallback = steps.contains(state.selectedStep) ? state.selectedStep : first
        let preferred = Self.preferredStep(steps: steps, statuses: state.capabilityStatuses, fallback: fallback)
        state.selectedStep = preferred
    }
}

private extension SetupStep {
    var capability: Capability? {
        switch self {
        case .server:
            return nil
        case .llm:
            return .llm
        case .stt:
            return .stt
        case .tts:
            return .tts
        }
    }
}

private extension CapabilityValidity.Status {
    var isValidStatus: Bool {
        if case .valid = self { return true }
        return false
    }
}
