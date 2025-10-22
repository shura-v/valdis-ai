import Combine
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

    struct SettingsSnapshot: Equatable, Sendable {
        var isFirstLaunch: Bool
        var isInitialSetupComplete: Bool

        init(isFirstLaunch: Bool, isInitialSetupComplete: Bool) {
            self.isFirstLaunch = isFirstLaunch
            self.isInitialSetupComplete = isInitialSetupComplete
        }

        static func make(from state: AppSettingsFeature.State) -> Self {
            Self(
                isFirstLaunch: state.isFirstLaunch,
                isInitialSetupComplete: state.isInitialSetupComplete
            )
        }
    }

    enum Route: Equatable {
        case welcome
        case setup
        case main

        static func resolve(from snapshot: SettingsSnapshot) -> Self {
            if snapshot.isInitialSetupComplete { return .main }
            if snapshot.isFirstLaunch { return .welcome }
            return .setup
        }
    }

    @CasePathable
    enum Action: Equatable {
        case observeSettings
        case startInitialSetup
        case completeInitialSetup
        case resetInitialSetup
        case showWelcome
        case settingsChanged(SettingsSnapshot)
    }

    @Dependency(\.appSettings)
    private var appSettings
    @Dependency(\.appSettingsClient)
    private var appSettingsClient

    private enum CancelID { case settings }

    var body: some ReducerOf<Self> {
        Reduce { state, action in
            switch action {
            case .observeSettings:
                return .run { [appSettings] send in
                    let store = await appSettings()
                    await Self.observeSettings(store: store, send: send)
                }
                .cancellable(id: CancelID.settings, cancelInFlight: true)

            case .startInitialSetup:
                state.route = .setup
                return .run { [appSettingsClient] _ in
                    await appSettingsClient.setFirstLaunch(false)
                }

            case .completeInitialSetup:
                state.route = .main
                return .run { [appSettingsClient] _ in
                    await appSettingsClient.setInitialSetupComplete(true)
                    await appSettingsClient.setFirstLaunch(false)
                }

            case .resetInitialSetup:
                state.route = .setup
                return .run { [appSettingsClient] _ in
                    await appSettingsClient.setInitialSetupComplete(false)
                }

            case .showWelcome:
                state.route = .welcome
                return .run { [appSettingsClient] _ in
                    await appSettingsClient.setInitialSetupComplete(false)
                    await appSettingsClient.setFirstLaunch(true)
                }

            case let .settingsChanged(snapshot):
                state.route = Route.resolve(from: snapshot)
                return .none
            }
        }
    }
}

extension RootFeature {
    @MainActor
    private static func observeSettings(
        store: StoreOf<AppSettingsFeature>,
        send: Send<Action>
    ) async {
        var previous: SettingsSnapshot?
        for await state in AsyncPublisher(store.publisher) {
            let snapshot = SettingsSnapshot.make(from: state)
            if snapshot != previous {
                previous = snapshot
                await send(.settingsChanged(snapshot))
            }
        }
    }
}

