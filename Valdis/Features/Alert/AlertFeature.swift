import ComposableArchitecture
import Foundation

@Reducer
struct AlertFeature {
    @ObservableState
    struct State: Equatable {
        @Presents var alert: AlertState<Action.AlertPresentationAction>?
    }

    enum Action: Equatable {
        case present(AlertDescriptor)
        case dismiss
        case alert(PresentationAction<AlertPresentationAction>)

        enum AlertPresentationAction: Equatable {
            case dismiss
        }
    }

    var body: some ReducerOf<Self> {
        Reduce { state, action in
            switch action {
            case let .present(descriptor):
                state.alert = descriptor.asAlertState()
                return .none

            case .dismiss:
                state.alert = nil
                return .none

            case .alert(.dismiss):
                state.alert = nil
                return .none

            case .alert(.presented(.dismiss)):
                state.alert = nil
                return .none
            }
        }
    }
}

private extension AlertDescriptor {
    func asAlertState() -> AlertState<AlertFeature.Action.AlertPresentationAction> {
        AlertState {
            TextState(title)
        } actions: {
            ButtonState(role: .cancel, action: .send(.dismiss)) {
                TextState(dismissTitle)
            }
        } message: {
            TextState(message)
        }
    }
}
