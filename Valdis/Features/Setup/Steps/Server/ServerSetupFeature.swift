import Combine
import ComposableArchitecture
import Foundation
import Security

@Reducer
struct ServerSetupFeature {
    @ObservableState
    struct State: Equatable {
        var isServerEnabled: Bool = false
        var localPort: String = ""
        var hasBootstrapped: Bool = false
        var storedLocalServerPort: Int = ProviderDefaults.LLM.ServerBacked.defaultPort
        var connectionView: RealtimeServerFeature.ConnectionViewState = .init()
        var localPassword: String = ""
        var appliedPassword: String = ""
        var hasLoadedPassword: Bool = false
    }

    enum Action: Equatable {
        case task
        case settingsUpdated(AppSettingsFeature.State)
        case connectionUpdated(RealtimeServerFeature.ConnectionViewState)
        case setServerEnabled(Bool)
        case setLocalPort(String)
        case setLocalPassword(String)
        case generatePassword
        case loadStoredPassword
        case storedPasswordLoaded(String)
        case applyChanges
        case retry
    }

    @Dependency(\.appSettings)
    private var appSettings
    @Dependency(\.appSettingsClient)
    private var appSettingsClient
    @Dependency(\.realtimeServerStore)
    private var realtimeServerStore

    private enum CancelID { case settings, connection, password }

    var body: some ReducerOf<Self> {
        Reduce { state, action in
            switch action {
            case .task:
                return .merge(
                    observeSettings(),
                    observeConnection(),
                    loadPassword()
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

            case let .setLocalPassword(rawValue):
                let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
                state.localPassword = trimmed
                return .none

            case .generatePassword:
                state.localPassword = Self.generatePassword()
                return .none

            case .loadStoredPassword:
                return loadPassword()

            case let .storedPasswordLoaded(password):
                state.appliedPassword = password
                state.hasLoadedPassword = true
                state.localPassword = password
                return .none

            case .applyChanges:
                guard state.hasPendingLocalChanges else { return .none }
                guard let port = state.validatedLocalPort() else { return .none }
                let shouldRetry = state.isServerEnabled
                let password = state.localPassword
                return .run { [appSettingsClient, realtimeServerStore] send in
                    if password.isEmpty {
                        _ = try? SecretRepo.shared.delete(for: RealtimeServerPassword.keychainRef)
                    } else {
                        _ = try? SecretRepo.shared.set(
                            password,
                            for: RealtimeServerPassword.keychainRef
                        )
                    }
                    await appSettingsClient.setRealtimeLocalServerPort(port)
                    if shouldRetry {
                        let realtimeStore = await realtimeServerStore()
                        await realtimeStore.send(.retry)
                    }
                    await send(.storedPasswordLoaded(password))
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
    func loadPassword() -> Effect<Action> {
        .run { send in
            let stored = try? SecretRepo.shared.get(for: RealtimeServerPassword.keychainRef)
            await send(.storedPasswordLoaded(stored ?? ""))
        }
        .cancellable(id: CancelID.password, cancelInFlight: true)
    }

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
        send(.settingsUpdated(store.state))
        for await state in AsyncPublisher(store.publisher) {
            send(.settingsUpdated(state))
        }
    }

    @MainActor
    func monitorConnection(
        store: StoreOf<RealtimeServerFeature>,
        send: Send<Action>
    ) async {
        send(.connectionUpdated(store.state.connectionView))
        for await state in AsyncPublisher(store.publisher) {
            send(.connectionUpdated(state.connectionView))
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
        if storedLocalServerPort != port { return true }
        return appliedPassword != localPassword
    }

    var canSubmitLocalChanges: Bool {
        switch connectionView.status {
        case .connecting, .disconnecting:
            return false
        case .idle, .connected, .error:
            break
        }
        guard hasPendingLocalChanges else { return false }
        return validatedLocalPort() != nil
    }

    var localConnectionError: RealtimeServerFeature.TransitionFailure? {
        connectionView.lastFailure
    }

    var lastAttemptPort: Int? { connectionView.lastAttemptPort }

    func validatedLocalPort() -> Int? {
        guard let port = Int(localPort), (1...65_535).contains(port) else { return nil }
        return port
    }
}

private extension ServerSetupFeature {
    static func generatePassword() -> String {
        let length = max(8, RealtimeServerPassword.byteLength)
        var bytes = [UInt8](repeating: 0, count: length)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        if status != errSecSuccess {
            return UUID().uuidString.replacingOccurrences(of: "-", with: "")
        }
        return Data(bytes).base64EncodedString()
    }
}
