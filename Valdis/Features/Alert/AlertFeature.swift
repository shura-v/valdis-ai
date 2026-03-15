import ComposableArchitecture
import Dependencies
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
            case primary(AlertDescriptor.Intent)
        }
    }

    @Dependency(\.llmSettingsNavigator) var llmSettingsNavigator
    @Dependency(\.systemSettingsClient) var systemSettingsClient

    var body: some ReducerOf<Self> {
        Reduce { state, action in
            switch action {
            case let .present(descriptor):
                guard state.alert == nil else { return .none }
                state.alert = descriptor.asAlertState()
                return .none

            case .dismiss:
                state.alert = nil
                return .none

            case .alert(.dismiss):
                state.alert = nil
                return .none

            case let .alert(.presented(.primary(intent))):
                state.alert = nil
                return primaryEffect(for: intent)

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
            if let primaryAction {
                ButtonState(action: .send(.primary(primaryAction.intent))) {
                    TextState(primaryAction.title)
                }
            }
            ButtonState(role: .cancel, action: .send(.dismiss)) {
                TextState(dismissTitle)
            }
        } message: {
            TextState(message)
        }
    }
}

private extension AlertFeature {
    func primaryEffect(for intent: AlertDescriptor.Intent) -> Effect<Action> {
        switch intent {
        case .openLlmSettings:
            return .run { [llmSettingsNavigator] _ in
                await llmSettingsNavigator.open()
            }
        case .openMicrophoneSettings:
            return .run { [systemSettingsClient] _ in
                await systemSettingsClient.open(.microphonePrivacy)
            }
        }
    }
}
