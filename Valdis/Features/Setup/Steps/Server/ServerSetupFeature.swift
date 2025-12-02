import Combine
import ComposableArchitecture
import Foundation

@Reducer
struct ServerSetupFeature {
    @ObservableState
    struct State: Equatable {
        var isServerEnabled: Bool = false
        var localPort: String = ""
        var hasBootstrapped: Bool = false
        var storedLocalServerPort: Int = ProviderDefaults.LLM.ServerBacked.defaultPort
        var connectionView: RealtimeServerFeature.ConnectionViewState = .init()
    }

    enum Action: Equatable {
        case task
        case settingsUpdated(AppSettingsFeature.State)
        case connectionUpdated(RealtimeServerFeature.ConnectionViewState)
        case setServerEnabled(Bool)
        case setLocalPort(String)
        case applyChanges
        case retry
    }

    @Dependency(\.appSettings)
    private var appSettings
    @Dependency(\.appSettingsClient)
    private var appSettingsClient
    @Dependency(\.realtimeServerStore)
    private var realtimeServerStore

    private enum CancelID { case settings, connection }

    var body: some ReducerOf<Self> {
        Reduce { state, action in
            switch action {
            case .task:
                return .merge(
                    observeSettings(),
                    observeConnection()
                )

            case let .settingsUpdated(settings):
                let storedPort = settings.realtimeLocalServerPort
                let shouldUpdatePortField = state.hasBootstrapped == false
                    || state.storedLocalServerPort != storedPort
                state.storedLocalServerPort = storedPort
                if shouldUpdatePortField {
                    state.localPort = String(storedPort)
                }
                state.isServerEnabled = settings.isLocalRealtimeServerEnabled
                state.hasBootstrapped = true
                return .none

            case let .connectionUpdated(connectionState):
                state.connectionView = connectionState
                return .none

            case let .setServerEnabled(newValue):
                state.isServerEnabled = newValue
                guard state.hasBootstrapped else { return .none }
                return .run { [appSettingsClient, realtimeServerStore] _ in
                    await appSettingsClient.setLocalRealtimeServerEnabled(newValue)
                    if newValue {
                        let realtimeStore = await realtimeServerStore()
                        await realtimeStore.send(.retry)
                    }
                }

            case let .setLocalPort(rawValue):
                let filtered = rawValue.filter { $0.isNumber }
                state.localPort = filtered
                return .none

            case .applyChanges:
                guard let port = state.validatedLocalPort() else { return .none }
                let shouldRetry = state.isServerEnabled
                return .run { [appSettingsClient, realtimeServerStore] _ in
                    await appSettingsClient.setRealtimeLocalServerPort(port)
                    if shouldRetry {
                        let realtimeStore = await realtimeServerStore()
                        await realtimeStore.send(.retry)
                    }
                }

            case .retry:
                return .run { [realtimeServerStore] _ in
                    let realtimeStore = await realtimeServerStore()
                    await realtimeStore.send(.retry)
                }
            }
        }
    }
}

private extension ServerSetupFeature {
    func observeSettings() -> Effect<Action> {
        .run { [appSettings] send in
            let store = await appSettings()
            await monitorSettings(store: store, send: send)
        }
        .cancellable(id: CancelID.settings, cancelInFlight: true)
    }

    func observeConnection() -> Effect<Action> {
        .run { [realtimeServerStore] send in
            let store = await realtimeServerStore()
            await monitorConnection(store: store, send: send)
        }
        .cancellable(id: CancelID.connection, cancelInFlight: true)
    }

    @MainActor
    func monitorSettings(
        store: StoreOf<AppSettingsFeature>,
        send: Send<Action>
    ) async {
        await send(.settingsUpdated(store.state))
        for await state in AsyncPublisher(store.publisher) {
            await send(.settingsUpdated(state))
        }
    }

    @MainActor
    func monitorConnection(
        store: StoreOf<RealtimeServerFeature>,
        send: Send<Action>
    ) async {
        await send(.connectionUpdated(store.state.connectionView))
        for await state in AsyncPublisher(store.publisher) {
            await send(.connectionUpdated(state.connectionView))
        }
    }
}

extension ServerSetupFeature.State {
    var defaultLocalPort: Int { ProviderDefaults.LLM.ServerBacked.defaultPort }
    var defaultLocalPortString: String { String(defaultLocalPort) }
    var appliedServerPort: Int { storedLocalServerPort }

    var remoteHelpCommand: String {
        "tailscale serve --bg --https \(appliedServerPort) 127.0.0.1:\(appliedServerPort)"
    }

    var hasPendingLocalChanges: Bool {
        guard let port = validatedLocalPort() else { return true }
        return storedLocalServerPort != port
    }

    var canSubmitLocalChanges: Bool {
        switch connectionView.status {
        case .connecting, .disconnecting:
            return false
        case .idle, .connected, .error:
            break
        }
        return hasPendingLocalChanges || connectionView.status == .error
    }

    var localConnectionError: RealtimeServerFeature.TransitionFailure? {
        connectionView.status == .error ? connectionView.lastFailure : nil
    }

    var lastAttemptPort: Int? { connectionView.lastAttemptPort }

    func validatedLocalPort() -> Int? {
        guard let port = Int(localPort), (1...65_535).contains(port) else { return nil }
        return port
    }
}
