import ComposableArchitecture
import Foundation

@Reducer
struct CapabilitySetupViewFeature {
    @ObservableState
    struct State: Equatable {
        var capability: Capability
        var latestSessionState: SessionState?
    }

    enum Action: Equatable {
        case task
        case sessionStateUpdated(SessionState?)
    }

    @Dependency(\.setupSessions) var setupSessions

    enum CancelID { case observation }

    var body: some ReducerOf<Self> {
        Reduce { state, action in
            switch action {
            case .task:
                let sessions = setupSessions
                let capability = state.capability
                return .run { send in
                    let stream = sessions.observe(capability)
                    for await value in stream {
                        await send(.sessionStateUpdated(value))
                    }
                }
                .cancellable(id: CancelID.observation, cancelInFlight: true)

            case let .sessionStateUpdated(value):
                state.latestSessionState = value
                return .none
            }
        }
    }
}
