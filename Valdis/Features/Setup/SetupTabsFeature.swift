import ComposableArchitecture
import Foundation

@Reducer
struct SetupTabsFeature {
    @ObservableState
    struct State: Equatable {
        var selectedStep: SetupStep = .general
        var channelStatuses: [Capability: SetupAggregator.ChannelStatus] = [:]
        var useTools = true
        var enabledLocalToolIDs: Set<String> = []
        var locationAuthorizationStatus: LocationAuthorizationStatus = .denied

        var toolsHasIssue: Bool {
            guard useTools else { return false }
            guard enabledLocalToolIDs.contains(ClientToolRegistry.nearbyPlaces.id) else { return false }
            return locationAuthorizationStatus != .authorized
        }
    }

    enum Action: Equatable {
        case task
        case setSelected(SetupStep)
        case snapshotUpdated(SetupAggregator.Snapshot)
        case useToolsChanged(Bool)
        case enabledLocalToolsChanged([String])
        case locationAuthorizationChanged(LocationAuthorizationStatus)
    }

    @Dependency(\.setupAggregator) var setupAggregator
    @Dependency(\.defaults) var defaults
    @Dependency(\.locationAuthorization) var locationAuthorization

    enum CancelID: Hashable {
        case snapshotObservation
        case useToolsObservation
        case enabledLocalToolsObservation
        case locationAuthorizationObservation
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

            case let .useToolsChanged(value):
                state.useTools = value
                return .none

            case let .enabledLocalToolsChanged(ids):
                state.enabledLocalToolIDs = Set(ids)
                return .none

            case let .locationAuthorizationChanged(status):
                state.locationAuthorizationStatus = status
                return .none
            }
        }
    }
}

extension SetupTabsFeature {
    func observeSetupSnapshots() -> Effect<Action> {
        .merge(
            .run { [setupAggregator] send in
                await setupAggregator.start()
                defer { Task { await setupAggregator.stop() } }
                let stream = await setupAggregator.subscribe()
                for await snapshot in stream {
                    guard Task.isCancelled == false else { break }
                    await send(.snapshotUpdated(snapshot))
                }
            }
            .cancellable(id: CancelID.snapshotObservation, cancelInFlight: true),
            .run { [defaults] send in
                for await value in defaults.observeBool(.useTools) {
                    guard Task.isCancelled == false else { break }
                    await send(.useToolsChanged(value ?? true))
                }
            }
            .cancellable(id: CancelID.useToolsObservation, cancelInFlight: true),
            .run { [defaults] send in
                for await value in defaults.observeStringArray(.enabledLocalTools) {
                    guard Task.isCancelled == false else { break }
                    await send(.enabledLocalToolsChanged(value ?? []))
                }
            }
            .cancellable(id: CancelID.enabledLocalToolsObservation, cancelInFlight: true),
            .run { [locationAuthorization] send in
                for await status in locationAuthorization.observe() {
                    guard Task.isCancelled == false else { break }
                    await send(.locationAuthorizationChanged(status))
                }
            }
            .cancellable(id: CancelID.locationAuthorizationObservation, cancelInFlight: true)
        )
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
        case .general:
            return nil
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
