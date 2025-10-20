import ComposableArchitecture

@Reducer
struct RootFeature {
    @ObservableState
    struct State: Equatable {
        var route: Route

        init(route: Route) {
            self.route = route
        }
    }

    enum Route: Equatable {
        case welcome
        case setup
        case main

        @MainActor
        static func resolve(from settings: AppSettings) -> Self {
            if settings.isInitialSetupComplete { return .main }
            if settings.isFirstLaunch { return .welcome }
            return .setup
        }
    }

    @CasePathable
    enum Action: Equatable {
        case observe
        case startInitialSetup
        case completeInitialSetup
        case resetInitialSetup
        case showWelcome
        case routeUpdated(Route)
    }

    @Dependency(\.appSettings)
    private var appSettings

    private enum CancelID { case settings }

    var body: some ReducerOf<Self> {
        Reduce { state, action in
            switch action {
            case .observe:
                return .run { [appSettings] send in
                    for await route in appSettings.observeRoute() {
                        await send(.routeUpdated(route))
                    }
                }
                .cancellable(id: CancelID.settings)

            case .startInitialSetup:
                state.route = .setup
                return .run { [appSettings] _ in
                    await appSettings.setFirstLaunch(false)
                }

            case .completeInitialSetup:
                state.route = .main
                return .run { [appSettings] _ in
                    await appSettings.setInitialSetupComplete(true)
                    await appSettings.setFirstLaunch(false)
                }

            case .resetInitialSetup:
                state.route = .setup
                return .run { [appSettings] _ in
                    await appSettings.setInitialSetupComplete(false)
                }

            case .showWelcome:
                state.route = .welcome
                return .none

            case let .routeUpdated(route):
                state.route = route
                return .none
            }
        }
    }
}
