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

        @MainActor
        static func make(from settings: AppSettings) -> Self {
            Self(
                isFirstLaunch: settings.isFirstLaunch,
                isInitialSetupComplete: settings.isInitialSetupComplete
            )
        }
    }

    enum Route: Equatable {
        case welcome
        case setup
        case main

        @MainActor
        static func resolve(from settings: AppSettings) -> Self {
            resolve(from: SettingsSnapshot.make(from: settings))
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
        let initialSnapshot = SettingsSnapshot.make(from: settings)

        return AsyncStream { continuation in
            _ = continuation.yield(initialSnapshot)

            let yieldSnapshot: @Sendable @MainActor () -> Void = {
                _ = continuation.yield(SettingsSnapshot.make(from: settings))
            }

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
