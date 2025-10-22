import ComposableArchitecture
import Foundation
import Logging

@Reducer
struct AppSettingsFeature {
    @ObservableState
    struct State: Equatable {
        var isFirstLaunch: Bool
        var isInitialSetupComplete: Bool
        var isLocalRealtimeServerEnabled: Bool
        var realtimeLocalServerPort: Int
        var activeConversationId: UUID?

        init(
            isFirstLaunch: Bool = true,
            isInitialSetupComplete: Bool = false,
            isLocalRealtimeServerEnabled: Bool = false,
            realtimeLocalServerPort: Int = ProviderDefaults.LLM.ServerBacked.defaultPort,
            activeConversationId: UUID? = nil
        ) {
            self.isFirstLaunch = isFirstLaunch
            self.isInitialSetupComplete = isInitialSetupComplete
            self.isLocalRealtimeServerEnabled = isLocalRealtimeServerEnabled
            self.realtimeLocalServerPort = realtimeLocalServerPort
            self.activeConversationId = activeConversationId
        }

        static func defaultsSnapshot(from defaults: any DefaultsService) -> Self {
            Self(
                isFirstLaunch: defaults.get(Bool.self, forKey: .isFirstLaunch) ?? true,
                isInitialSetupComplete: defaults.get(Bool.self, forKey: .isInitialSetupComplete) ?? false,
                isLocalRealtimeServerEnabled: defaults.get(Bool.self, forKey: .isLocalRealtimeServerEnabled) ?? false,
                realtimeLocalServerPort: defaults.get(Int.self, forKey: .realtimeLocalServerPort)
                    ?? ProviderDefaults.LLM.ServerBacked.defaultPort,
                activeConversationId: defaults.get(UUID.self, forKey: .activeConversationId)
            )
        }
    }

    @CasePathable
    enum Action: Equatable {
        case task
        case didLoad(State)
        case setFirstLaunch(Bool)
        case setInitialSetupComplete(Bool)
        case setLocalRealtimeServerEnabled(Bool)
        case setRealtimeLocalServerPort(Int)
        case setActiveConversationId(UUID?)
    }

    private let defaults: any DefaultsService
    private let logger = Logger(label: "Valdis.AppSettingsFeature")

    init(defaults: any DefaultsService = UserDefaultsService()) {
        self.defaults = defaults
    }

    var body: some ReducerOf<Self> {
        Reduce { state, action in
            switch action {
            case .task:
                return .run { [defaults, logger] send in
                    logger.debug("Loading settings from defaults")
                    let snapshot = State.defaultsSnapshot(from: defaults)
                    await send(.didLoad(snapshot))
                }

            case let .didLoad(snapshot):
                state = snapshot
                return .none

            case let .setFirstLaunch(value):
                guard state.isFirstLaunch != value else { return .none }
                state.isFirstLaunch = value
                return persist { [defaults] in
                    defaults.set(value, forKey: .isFirstLaunch)
                }

            case let .setInitialSetupComplete(value):
                guard state.isInitialSetupComplete != value else { return .none }
                state.isInitialSetupComplete = value
                return persist { [defaults] in
                    defaults.set(value, forKey: .isInitialSetupComplete)
                }

            case let .setLocalRealtimeServerEnabled(value):
                guard state.isLocalRealtimeServerEnabled != value else { return .none }
                state.isLocalRealtimeServerEnabled = value
                return persist { [defaults] in
                    defaults.set(value, forKey: .isLocalRealtimeServerEnabled)
                }

            case let .setRealtimeLocalServerPort(port):
                guard state.realtimeLocalServerPort != port else { return .none }
                state.realtimeLocalServerPort = port
                return persist { [defaults] in
                    defaults.set(port, forKey: .realtimeLocalServerPort)
                }

            case let .setActiveConversationId(id):
                guard state.activeConversationId != id else { return .none }
                state.activeConversationId = id
                return persist { [defaults] in
                    defaults.set(id, forKey: .activeConversationId)
                }
            }
        }
    }

    private func persist(_ operation: @escaping @Sendable () -> Void) -> Effect<Action> {
        .run { _ in operation() }
    }
}

extension AppSettingsFeature {
    static func reset(defaults: any DefaultsService = UserDefaultsService()) {
        defaults.remove(.isFirstLaunch)
        defaults.remove(.isInitialSetupComplete)
        defaults.remove(.isLocalRealtimeServerEnabled)
        defaults.remove(.realtimeLocalServerPort)
        defaults.remove(.activeConversationId)
    }
}
