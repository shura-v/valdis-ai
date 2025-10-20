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

        @MainActor
        init(settings: AppSettings) {
            self.isFirstLaunch = settings.isFirstLaunch
            self.isInitialSetupComplete = settings.isInitialSetupComplete
        }
    }

    enum Route: Equatable {
        case welcome
        case setup
        case main

        @MainActor
        static func resolve(from settings: AppSettings) -> Self {
            resolve(from: SettingsSnapshot(settings: settings))
        }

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
                    let settings = await appSettings()
                    var previous: SettingsSnapshot?
                    let stream = await RootFeature.settingsStream(from: settings)
                    for await snapshot in stream {
                        if snapshot != previous {
                            previous = snapshot
                            await send(.settingsChanged(snapshot))
                        }
                    }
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
    fileprivate static func settingsStream(from settings: AppSettings) -> AsyncStream<SettingsSnapshot> {
        AsyncStream { continuation in
            let yieldSnapshot: @Sendable () -> Void = {
                _ = continuation.yield(SettingsSnapshot(settings: settings))
            }

            yieldSnapshot()

            let observers: [Task<Void, Never>] = [
                Task { @MainActor in
                    for await _ in settings.$isFirstLaunch.values {
                        yieldSnapshot()
                    }
                },
                Task { @MainActor in
                    for await _ in settings.$isInitialSetupComplete.values {
                        yieldSnapshot()
                    }
                }
            ]

            continuation.onTermination = { _ in
                observers.forEach { $0.cancel() }
            }
        }
    }
}
