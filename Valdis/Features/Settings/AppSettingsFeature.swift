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
        var isAvatarSurfaceActive: Bool
        var isDebugLoggingEnabled: Bool
        var isDebugLoggingEffective: Bool
        var useMacInferenceSettingsForServerBacked: Bool
        var realtimeLocalServerPort: Int
        var activeConversationId: UUID?
        var languageCode: String
        var globalSystemPrompt: String
        var useTools: Bool
        var enabledLocalTools: [String]
        var useServerTools: Bool
        var webSearchEnabled: Bool

        init(
            isFirstLaunch: Bool = true,
            isInitialSetupComplete: Bool = false,
            isLocalRealtimeServerEnabled: Bool = false,
            isAvatarSurfaceActive: Bool = false,
            isDebugLoggingEnabled: Bool = false,
            isDebugLoggingEffective: Bool = false,
            useMacInferenceSettingsForServerBacked: Bool = true,
            realtimeLocalServerPort: Int = ProviderDefaults.LLM.ServerBacked.defaultPort,
            activeConversationId: UUID? = nil,
            languageCode: String = AppSettingsFeature.defaultLanguageCode(),
            globalSystemPrompt: String = "",
            useTools: Bool = true,
            enabledLocalTools: [String] = [],
            useServerTools: Bool = false,
            webSearchEnabled: Bool = false
        ) {
            self.isFirstLaunch = isFirstLaunch
            self.isInitialSetupComplete = isInitialSetupComplete
            self.isLocalRealtimeServerEnabled = isLocalRealtimeServerEnabled
            self.isAvatarSurfaceActive = isAvatarSurfaceActive
            self.isDebugLoggingEnabled = isDebugLoggingEnabled
            self.isDebugLoggingEffective = isDebugLoggingEffective
            self.useMacInferenceSettingsForServerBacked = useMacInferenceSettingsForServerBacked
            self.realtimeLocalServerPort = realtimeLocalServerPort
            self.activeConversationId = activeConversationId
            self.languageCode = languageCode
            self.globalSystemPrompt = globalSystemPrompt
            self.useTools = useTools
            self.enabledLocalTools = enabledLocalTools
            self.useServerTools = useServerTools
            self.webSearchEnabled = webSearchEnabled
        }

        static func defaultsSnapshot(from defaults: any DefaultsService) -> Self {
            let storedLanguage = defaults.get(String.self, forKey: .languageCode)
            let resolvedLanguage = storedLanguage.flatMap(AppSettingsFeature.normalizedLanguageIdentifier)
                ?? AppSettingsFeature.defaultLanguageCode()
            return Self(
                isFirstLaunch: defaults.get(Bool.self, forKey: .isFirstLaunch) ?? true,
                isInitialSetupComplete: defaults.get(Bool.self, forKey: .isInitialSetupComplete) ?? false,
                isLocalRealtimeServerEnabled: defaults.get(Bool.self, forKey: .isLocalRealtimeServerEnabled) ?? false,
                isAvatarSurfaceActive: defaults.get(Bool.self, forKey: .isAvatarSurfaceActive) ?? false,
                isDebugLoggingEnabled: defaults.get(Bool.self, forKey: .isDebugLoggingEnabled) ?? false,
                isDebugLoggingEffective: defaults.get(Bool.self, forKey: .isDebugLoggingEnabled) ?? false,
                useMacInferenceSettingsForServerBacked: defaults.get(
                    Bool.self,
                    forKey: .useMacInferenceSettingsForServerBacked
                ) ?? true,
                realtimeLocalServerPort: defaults.get(Int.self, forKey: .realtimeLocalServerPort)
                    ?? ProviderDefaults.LLM.ServerBacked.defaultPort,
                activeConversationId: defaults.get(UUID.self, forKey: .activeConversationId),
                languageCode: resolvedLanguage,
                globalSystemPrompt: defaults.get(String.self, forKey: .globalSystemPrompt) ?? "",
                useTools: defaults.get(Bool.self, forKey: .useTools) ?? true,
                enabledLocalTools: defaults.get([String].self, forKey: .enabledLocalTools) ?? [],
                useServerTools: defaults.get(Bool.self, forKey: .useServerTools) ?? false,
                webSearchEnabled: defaults.get(Bool.self, forKey: .webSearchEnabled) ?? false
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
        case setAvatarActive(Bool)
        case setDebugLoggingEnabled(Bool)
        case setUseMacInferenceSettingsForServerBacked(Bool)
        case setRealtimeLocalServerPort(Int)
        case setActiveConversationId(UUID?)
        case setLanguageCode(String)
        case setGlobalSystemPrompt(String)
        case setUseTools(Bool)
        case setEnabledLocalTools([String])
        case setUseServerTools(Bool)
        case setWebSearchEnabled(Bool)
        case defaultsFirstLaunchChanged(Bool?)
        case defaultsInitialSetupChanged(Bool?)
        case defaultsLocalRealtimeServerEnabledChanged(Bool?)
        case defaultsChatAvatarEnabledChanged(Bool?)
        case defaultsDebugLoggingEnabledChanged(Bool?)
        case defaultsUseMacInferenceSettingsForServerBackedChanged(Bool?)
        case defaultsRealtimeLocalServerPortChanged(Int?)
        case defaultsActiveConversationChanged(UUID?)
        case defaultsLanguageChanged(String?)
        case defaultsGlobalSystemPromptChanged(String?)
        case defaultsUseToolsChanged(Bool?)
        case defaultsEnabledLocalToolsChanged([String]?)
        case defaultsUseServerToolsChanged(Bool?)
        case defaultsWebSearchEnabledChanged(Bool?)
    }

    private let logger = Logger(label: "Valdis.AppSettingsFeature")

    @Dependency(\.defaults) private var defaults

    private enum CancelID { case observers }

    var body: some ReducerOf<Self> {
        Reduce { state, action in
            switch action {
            case .task:
                return .merge(
                    .run { [defaults, logger] send in
                        logger.debug("Loading settings from defaults")
                        let storedLanguage = defaults.getString(.languageCode)
                        let resolvedLanguage = storedLanguage.flatMap(AppSettingsFeature.normalizedLanguageIdentifier)
                            ?? AppSettingsFeature.defaultLanguageCode()
                        if storedLanguage != resolvedLanguage {
                            defaults.setString(resolvedLanguage, .languageCode)
                        }
                        let snapshot = State(
                            isFirstLaunch: defaults.getBool(.isFirstLaunch) ?? true,
                            isInitialSetupComplete: defaults.getBool(.isInitialSetupComplete) ?? false,
                            isLocalRealtimeServerEnabled: defaults
                                .getBool(.isLocalRealtimeServerEnabled) ?? false,
                            isAvatarSurfaceActive: defaults
                                .getBool(.isAvatarSurfaceActive) ?? false,
                            isDebugLoggingEnabled: defaults.getBool(.isDebugLoggingEnabled) ?? false,
                            isDebugLoggingEffective: defaults.getBool(.isDebugLoggingEnabled) ?? false,
                            useMacInferenceSettingsForServerBacked: defaults
                                .getBool(.useMacInferenceSettingsForServerBacked) ?? true,
                            realtimeLocalServerPort: defaults
                                .getInt(.realtimeLocalServerPort)
                                ?? ProviderDefaults.LLM.ServerBacked.defaultPort,
                            activeConversationId: defaults.getUUID(.activeConversationId),
                            languageCode: resolvedLanguage,
                            globalSystemPrompt: defaults.getString(.globalSystemPrompt) ?? "",
                            useTools: defaults.getBool(.useTools) ?? true,
                            enabledLocalTools: defaults.getStringArray(.enabledLocalTools) ?? [],
                            useServerTools: defaults.getBool(.useServerTools) ?? false,
                            webSearchEnabled: defaults.getBool(.webSearchEnabled) ?? false
                        )
                        await send(.didLoad(snapshot))
                    },
                    observeDefaults()
                )

            case let .didLoad(snapshot):
                state = snapshot
                return .none

            case let .setFirstLaunch(value):
                guard state.isFirstLaunch != value else { return .none }
                state.isFirstLaunch = value
                return .run { [defaults] _ in
                    defaults.setBool(value, .isFirstLaunch)
                }

            case let .setInitialSetupComplete(value):
                guard state.isInitialSetupComplete != value else { return .none }
                state.isInitialSetupComplete = value
                return .run { [defaults] _ in
                    defaults.setBool(value, .isInitialSetupComplete)
                }

            case let .setLocalRealtimeServerEnabled(value):
                guard state.isLocalRealtimeServerEnabled != value else { return .none }
                state.isLocalRealtimeServerEnabled = value
                return .run { [defaults] _ in
                    defaults.setBool(value, .isLocalRealtimeServerEnabled)
                }

            case let .setAvatarActive(value):
                guard state.isAvatarSurfaceActive != value else { return .none }
                state.isAvatarSurfaceActive = value
                return .run { [defaults] _ in
                    defaults.setBool(value, .isAvatarSurfaceActive)
                }

            case let .setDebugLoggingEnabled(value):
                guard state.isDebugLoggingEnabled != value else { return .none }
                state.isDebugLoggingEnabled = value
                return .run { [defaults] _ in
                    defaults.setBool(value, .isDebugLoggingEnabled)
                }

            case let .setUseMacInferenceSettingsForServerBacked(value):
                guard state.useMacInferenceSettingsForServerBacked != value else { return .none }
                state.useMacInferenceSettingsForServerBacked = value
                return .run { [defaults] _ in
                    defaults.setBool(value, .useMacInferenceSettingsForServerBacked)
                }

            case let .setRealtimeLocalServerPort(port):
                guard state.realtimeLocalServerPort != port else { return .none }
                state.realtimeLocalServerPort = port
                return .run { [defaults] _ in
                    defaults.setInt(port, .realtimeLocalServerPort)
                }

            case let .setActiveConversationId(id):
                guard state.activeConversationId != id else { return .none }
                state.activeConversationId = id
                return .run { [defaults] _ in
                    defaults.setUUID(id, .activeConversationId)
                }

            case let .setLanguageCode(code):
                let normalized = AppSettingsFeature.normalizedLanguageIdentifier(code)
                    ?? AppSettingsFeature.defaultLanguageCode()
                guard state.languageCode != normalized else { return .none }
                state.languageCode = normalized
                return .run { [defaults, normalized] _ in
                    defaults.setString(normalized, .languageCode)
                }

            case let .setGlobalSystemPrompt(value):
                guard state.globalSystemPrompt != value else { return .none }
                state.globalSystemPrompt = value
                return .run { [defaults] _ in
                    defaults.setString(value, .globalSystemPrompt)
                }

            case let .setUseTools(value):
                guard state.useTools != value else { return .none }
                state.useTools = value
                return .run { [defaults] _ in
                    defaults.setBool(value, .useTools)
                }

            case let .setEnabledLocalTools(ids):
                let sorted = ids.sorted()
                guard state.enabledLocalTools != sorted else { return .none }
                state.enabledLocalTools = sorted
                return .run { [defaults] _ in
                    defaults.setStringArray(sorted, .enabledLocalTools)
                }

            case let .setUseServerTools(value):
                guard state.useServerTools != value else { return .none }
                state.useServerTools = value
                return .run { [defaults] _ in
                    defaults.setBool(value, .useServerTools)
                }

            case let .setWebSearchEnabled(value):
                guard state.webSearchEnabled != value else { return .none }
                state.webSearchEnabled = value
                return .run { [defaults] _ in
                    defaults.setBool(value, .webSearchEnabled)
                }

            case let .defaultsFirstLaunchChanged(value):
                let resolved = value ?? true
                if state.isFirstLaunch != resolved {
                    state.isFirstLaunch = resolved
                }
                return .none

            case let .defaultsInitialSetupChanged(value):
                let resolved = value ?? false
                if state.isInitialSetupComplete != resolved {
                    state.isInitialSetupComplete = resolved
                }
                return .none

            case let .defaultsLocalRealtimeServerEnabledChanged(value):
                let resolved = value ?? false
                if state.isLocalRealtimeServerEnabled != resolved {
                    state.isLocalRealtimeServerEnabled = resolved
                }
                return .none

            case let .defaultsChatAvatarEnabledChanged(value):
                let resolved = value ?? false
                if state.isAvatarSurfaceActive != resolved {
                    state.isAvatarSurfaceActive = resolved
                }
                return .none

            case let .defaultsDebugLoggingEnabledChanged(value):
                let resolved = value ?? false
                if state.isDebugLoggingEnabled != resolved {
                    state.isDebugLoggingEnabled = resolved
                }
                return .none

            case let .defaultsUseMacInferenceSettingsForServerBackedChanged(value):
                let resolved = value ?? true
                if state.useMacInferenceSettingsForServerBacked != resolved {
                    state.useMacInferenceSettingsForServerBacked = resolved
                }
                return .none

            case let .defaultsRealtimeLocalServerPortChanged(value):
                let resolved = value ?? ProviderDefaults.LLM.ServerBacked.defaultPort
                if state.realtimeLocalServerPort != resolved {
                    state.realtimeLocalServerPort = resolved
                }
                return .none

            case let .defaultsActiveConversationChanged(value):
                if state.activeConversationId != value {
                    state.activeConversationId = value
                }
                return .none

            case let .defaultsLanguageChanged(value):
                let resolved = value.flatMap(AppSettingsFeature.normalizedLanguageIdentifier)
                    ?? AppSettingsFeature.defaultLanguageCode()
                guard state.languageCode != resolved else { return .none }
                state.languageCode = resolved
                return .none

            case let .defaultsGlobalSystemPromptChanged(value):
                let resolved = value ?? ""
                if state.globalSystemPrompt != resolved {
                    state.globalSystemPrompt = resolved
                }
                return .none

            case let .defaultsUseToolsChanged(value):
                let resolved = value ?? true
                if state.useTools != resolved {
                    state.useTools = resolved
                }
                return .none

            case let .defaultsEnabledLocalToolsChanged(value):
                let resolved = value ?? []
                if state.enabledLocalTools != resolved {
                    state.enabledLocalTools = resolved
                }
                return .none

            case let .defaultsUseServerToolsChanged(value):
                let resolved = value ?? false
                if state.useServerTools != resolved {
                    state.useServerTools = resolved
                }
                return .none

            case let .defaultsWebSearchEnabledChanged(value):
                let resolved = value ?? false
                if state.webSearchEnabled != resolved {
                    state.webSearchEnabled = resolved
                }
                return .none
            }
        }
    }
}

extension AppSettingsFeature {
    static func reset(defaults: any DefaultsService = UserDefaultsService()) {
        defaults.remove(.isFirstLaunch)
        defaults.remove(.isInitialSetupComplete)
        defaults.remove(.isLocalRealtimeServerEnabled)
        defaults.remove(.isAvatarSurfaceActive)
        defaults.remove(.isDebugLoggingEnabled)
        defaults.remove(.useMacInferenceSettingsForServerBacked)
        defaults.remove(.realtimeLocalServerPort)
        defaults.remove(.activeConversationId)
        defaults.remove(.languageCode)
        defaults.remove(.globalSystemPrompt)
        defaults.remove(.useTools)
        defaults.remove(.enabledLocalTools)
        defaults.remove(.useServerTools)
        defaults.remove(.webSearchEnabled)
        defaults.remove(.webSearchProviderKind)
        defaults.remove(.webSearchSearXNGBaseURL)
        defaults.remove(.webSearchSearXNGAuthMode)
    }

    static func defaultLanguageCode() -> String {
        let candidates = Locale.preferredLanguages + [Locale.current.identifier]
        for identifier in candidates {
            if let code = normalizedLanguageIdentifier(identifier) {
                return code
            }
        }
        return "en"
    }

    static func normalizedLanguageIdentifier(_ identifier: String) -> String? {
        AppLanguage.normalizedSettingsLanguageIdentifier(identifier)
    }
}

private extension AppSettingsFeature {
    func observeDefaults() -> Effect<Action> {
        .merge(
            .run { [defaults] send in
                for await value in defaults.observeBool(.isFirstLaunch) {
                    await send(.defaultsFirstLaunchChanged(value))
                }
            },
            .run { [defaults] send in
                for await value in defaults.observeBool(.isInitialSetupComplete) {
                    await send(.defaultsInitialSetupChanged(value))
                }
            },
            .run { [defaults] send in
                for await value in defaults.observeBool(.isLocalRealtimeServerEnabled) {
                    await send(.defaultsLocalRealtimeServerEnabledChanged(value))
                }
            },
            .run { [defaults] send in
                for await value in defaults.observeBool(.isAvatarSurfaceActive) {
                    await send(.defaultsChatAvatarEnabledChanged(value))
                }
            },
            .run { [defaults] send in
                for await value in defaults.observeBool(.isDebugLoggingEnabled) {
                    await send(.defaultsDebugLoggingEnabledChanged(value))
                }
            },
            .run { [defaults] send in
                for await value in defaults.observeBool(.useMacInferenceSettingsForServerBacked) {
                    await send(.defaultsUseMacInferenceSettingsForServerBackedChanged(value))
                }
            },
            .run { [defaults] send in
                for await value in defaults.observeInt(.realtimeLocalServerPort) {
                    await send(.defaultsRealtimeLocalServerPortChanged(value))
                }
            },
            .run { [defaults] send in
                for await value in defaults.observeUUID(.activeConversationId) {
                    await send(.defaultsActiveConversationChanged(value))
                }
            },
            .run { [defaults] send in
                for await value in defaults.observeString(.languageCode) {
                    await send(.defaultsLanguageChanged(value))
                }
            },
            .run { [defaults] send in
                for await value in defaults.observeString(.globalSystemPrompt) {
                    await send(.defaultsGlobalSystemPromptChanged(value))
                }
            },
            .run { [defaults] send in
                for await value in defaults.observeBool(.useTools) {
                    await send(.defaultsUseToolsChanged(value))
                }
            },
            .run { [defaults] send in
                for await value in defaults.observeStringArray(.enabledLocalTools) {
                    await send(.defaultsEnabledLocalToolsChanged(value))
                }
            },
            .run { [defaults] send in
                for await value in defaults.observeBool(.useServerTools) {
                    await send(.defaultsUseServerToolsChanged(value))
                }
            },
            .run { [defaults] send in
                for await value in defaults.observeBool(.webSearchEnabled) {
                    await send(.defaultsWebSearchEnabledChanged(value))
                }
            }
        )
        .cancellable(id: CancelID.observers, cancelInFlight: true)
    }
}
