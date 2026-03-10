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

            case let .snapshotUpdated(snapshot):
                let statuses = Self.statuses(from: snapshot)
                guard state.channelStatuses != statuses else { return .none }
                state.channelStatuses = statuses
                let steps = SetupStep.settingsOrdered()
                if steps.contains(state.selectedStep) == false, let first = steps.first {
                    state.selectedStep = first
                }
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
        case .tools:
            return nil
        case .about:
            return nil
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
