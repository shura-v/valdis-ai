import ComposableArchitecture
import Foundation

@Reducer
struct SetupTabsFeature {
    @ObservableState
    struct State: Equatable {
        var selectedStep: SetupStep = .server
        var channelStatuses: [Capability: SetupAggregator.ChannelStatus] = [:]
    }

    enum Action: Equatable {
        case task
        case setSelected(SetupStep)
        case refreshPreferredStep
        case snapshotUpdated(SetupAggregator.Snapshot)
    }

    @Dependency(\.setupAggregator) var setupAggregator

    enum CancelID: Hashable {
        case snapshotObservation
    }

    var body: some ReducerOf<Self> {
        Reduce { state, action in
            switch action {
            case .task:
                return observeSetupSnapshots()

            case let .setSelected(step):
                state.selectedStep = step
                return .none

            case .refreshPreferredStep:
                enforcePreferredStep(for: &state)
                return .none

            case let .snapshotUpdated(snapshot):
                let statuses = Self.statuses(from: snapshot)
                guard state.channelStatuses != statuses else { return .none }
                state.channelStatuses = statuses
                enforcePreferredStep(for: &state)
                return .none
            }
        }
    }
}

extension SetupTabsFeature {
    func observeSetupSnapshots() -> Effect<Action> {
        .run { [setupAggregator] send in
            await setupAggregator.start()
            defer { Task { await setupAggregator.stop() } }
            let stream = await setupAggregator.subscribe()
            for await snapshot in stream {
                guard Task.isCancelled == false else { break }
                await send(.snapshotUpdated(snapshot))
            }
        }
        .cancellable(id: CancelID.snapshotObservation, cancelInFlight: true)
    }

    static func statuses(from snapshot: SetupAggregator.Snapshot) -> [Capability: SetupAggregator.ChannelStatus] {
        snapshot.channels.reduce(into: [:]) { result, entry in
            result[entry.key.capability] = entry.value.resource
        }
    }

    static func preferredStep(
        steps: [SetupStep],
        statuses: [Capability: SetupAggregator.ChannelStatus],
        fallback: SetupStep
    ) -> SetupStep {
        for step in steps {
            guard let capability = step.capability else { continue }
            let status = statuses[capability]
            if status?.isHealthyStatus != true {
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
        let preferred = Self.preferredStep(steps: steps, statuses: state.channelStatuses, fallback: fallback)
        state.selectedStep = preferred
    }
}

extension SetupStep {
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

private extension SetupAggregator.ChannelStatus {
    var isHealthyStatus: Bool {
        switch self {
        case .ok, .notApplicable:
            return true
        case .missing, .unavailable, .languageMismatch:
            return false
        }
    }
}
