import ComposableArchitecture
import Foundation

@Reducer
struct ToolsSettingsFeature {
    @ObservableState
    struct State: Equatable {
        var useTools: Bool = true
        var enabledLocalToolIDs: Set<String> = []
        var useServerTools: Bool = false
        var hasLoadedSettings = false
        var locationAuthorizationStatus: LocationAuthorizationStatus = .denied
        var mcpConfigFileURL: URL?
        var mcpConfigError: AppError?
        var webSearchProviderKind: WebSearchProviderKind = .brave
        var webSearchSearXNGBaseURL = ""
        var webSearchSearXNGAuthMode: SearXNGAuthMode = .none
        var webSearchBraveAPIKey = ""
        var webSearchSearXNGBearerToken = ""
        var hasStoredBraveAPIKey = false
        var hasStoredSearXNGBearerToken = false
        var webSearchSecretError: AppError?

        var locationPermissionWarning: String? {
            guard enabledLocalToolIDs.contains(ClientToolRegistry.nearbyPlaces.id) else { return nil }

            switch locationAuthorizationStatus {
            case .authorized:
                return nil
            case .denied:
                return "Location access is denied. Allow it in System Settings to use this tool."
            }
        }

        var shouldShowLocationSystemSettingsButton: Bool {
            guard enabledLocalToolIDs.contains(ClientToolRegistry.nearbyPlaces.id) else { return false }
            switch locationAuthorizationStatus {
            case .denied:
                return true
            case .authorized:
                return false
            }
        }
    }

    struct AppSettingsSnapshot: Equatable, Sendable {
        var useTools: Bool
        var enabledLocalTools: [String]
        var useServerTools: Bool
    }

    @CasePathable
    enum Action: Equatable {
        case task
        case appSettingsChanged(AppSettingsSnapshot)
        case setUseTools(Bool)
        case setLocalToolEnabled(String, Bool)
        case setUseServerTools(Bool)
        case loadWebSearchSettings
        case webSearchSettingsLoaded(WebSearchSettingsPayload)
        case setWebSearchProviderKind(WebSearchProviderKind)
        case setWebSearchSearXNGBaseURL(String)
        case setWebSearchSearXNGAuthMode(SearXNGAuthMode)
        case setWebSearchBraveAPIKey(String)
        case saveWebSearchBraveAPIKey
        case clearWebSearchBraveAPIKey
        case setWebSearchSearXNGBearerToken(String)
        case saveWebSearchSearXNGBearerToken
        case clearWebSearchSearXNGBearerToken
        case webSearchSecretOperationResponse(WebSearchSecretOperation, Result<Bool, AppError>)
        case reloadMCPConfig
        case reloadMCPConfigResponse(Result<MCPConfigFileSnapshot, AppError>)
        case editMCPConfig
        case editMCPConfigSucceeded
        case editMCPConfigFailed(AppError)
        case locationAuthorizationStatusChanged(LocationAuthorizationStatus)
    }

    @Dependency(\.appSettingsClient)
    private var appSettingsClient
    @Dependency(\.defaults)
    private var defaults
    @Dependency(\.secretsClient)
    private var secretsClient
    @Dependency(\.locationAuthorization)
    private var locationAuthorization
    @Dependency(\.mcpConfigFileClient)
    private var mcpConfigFileClient

    private enum CancelID: Hashable {
        case locationAuthorizationObservation
    }

    var body: some ReducerOf<Self> {
        Reduce { state, action in
            switch action {
            case .task:
                return .merge(
                    .run { [locationAuthorization] send in
                        for await status in locationAuthorization.observe() {
                            await send(.locationAuthorizationStatusChanged(status))
                        }
                    }
                    .cancellable(id: CancelID.locationAuthorizationObservation, cancelInFlight: true),
                    .send(.loadWebSearchSettings),
                    .send(.reloadMCPConfig)
                )

            case let .appSettingsChanged(snapshot):
                state.useTools = snapshot.useTools
                state.enabledLocalToolIDs = Set(snapshot.enabledLocalTools)
                state.useServerTools = snapshot.useServerTools
                state.hasLoadedSettings = true
                return .none

            case let .setUseTools(value):
                guard state.useTools != value else { return .none }
                state.useTools = value
                return .run { [appSettingsClient] _ in
                    await appSettingsClient.setUseTools(value)
                }

            case let .setLocalToolEnabled(id, isEnabled):
                let shouldRequestLocationAuthorization = (
                    id == ClientToolRegistry.nearbyPlaces.id &&
                    isEnabled
                )

                if isEnabled {
                    state.enabledLocalToolIDs.insert(id)
                } else {
                    state.enabledLocalToolIDs.remove(id)
                }

                let sorted = state.enabledLocalToolIDs.sorted()
                return .merge(
                    .run { [appSettingsClient] _ in
                        await appSettingsClient.setEnabledLocalTools(sorted)
                    },
                    .run { [locationAuthorization] _ in
                        guard shouldRequestLocationAuthorization else { return }
                        await locationAuthorization.requestAuthorization()
                    }
                )

            case let .locationAuthorizationStatusChanged(status):
                guard state.locationAuthorizationStatus != status else {
                    return .none
                }
                state.locationAuthorizationStatus = status
                return .none

            case let .setUseServerTools(value):
                guard state.useServerTools != value else { return .none }
                state.useServerTools = value
                return .run { [appSettingsClient] _ in
                    await appSettingsClient.setUseServerTools(value)
                }

            case .loadWebSearchSettings:
                return .run { [defaults, secretsClient] send in
                    let provider = defaults.getString(.webSearchProviderKind)
                        .flatMap(WebSearchProviderKind.init(rawValue:))
                        ?? .brave
                    let authMode = defaults.getString(.webSearchSearXNGAuthMode)
                        .flatMap(SearXNGAuthMode.init(rawValue:))
                        ?? .none
                    let payload = WebSearchSettingsPayload(
                        providerKind: provider,
                        searxngBaseURL: defaults.getString(.webSearchSearXNGBaseURL) ?? "",
                        searxngAuthMode: authMode,
                        hasStoredBraveAPIKey: await secretsClient.hasSecret(
                            WebSearchKeychainRef.apiKey(for: .brave)
                        ),
                        hasStoredSearXNGBearerToken: await secretsClient.hasSecret(
                            WebSearchKeychainRef.searxngBearerToken
                        )
                    )
                    await send(.webSearchSettingsLoaded(payload))
                }

            case let .webSearchSettingsLoaded(payload):
                state.webSearchProviderKind = payload.providerKind
                state.webSearchSearXNGBaseURL = payload.searxngBaseURL
                state.webSearchSearXNGAuthMode = payload.searxngAuthMode
                state.hasStoredBraveAPIKey = payload.hasStoredBraveAPIKey
                state.hasStoredSearXNGBearerToken = payload.hasStoredSearXNGBearerToken
                state.webSearchSecretError = nil
                return .none

            case let .setWebSearchProviderKind(kind):
                guard state.webSearchProviderKind != kind else { return .none }
                state.webSearchProviderKind = kind
                return .run { [defaults] _ in
                    defaults.setString(kind.rawValue, .webSearchProviderKind)
                }

            case let .setWebSearchSearXNGBaseURL(value):
                state.webSearchSearXNGBaseURL = value
                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                return .run { [defaults] _ in
                    defaults.setString(trimmed.isEmpty ? nil : trimmed, .webSearchSearXNGBaseURL)
                }

            case let .setWebSearchSearXNGAuthMode(mode):
                guard state.webSearchSearXNGAuthMode != mode else { return .none }
                state.webSearchSearXNGAuthMode = mode
                return .run { [defaults] _ in
                    defaults.setString(mode.rawValue, .webSearchSearXNGAuthMode)
                }

            case let .setWebSearchBraveAPIKey(value):
                state.webSearchBraveAPIKey = value
                state.webSearchSecretError = nil
                return .none

            case .saveWebSearchBraveAPIKey:
                let secret = state.webSearchBraveAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
                guard secret.isEmpty == false else { return .none }
                return saveWebSearchSecret(
                    secret,
                    ref: WebSearchKeychainRef.apiKey(for: .brave),
                    operation: .saveBraveAPIKey
                )

            case .clearWebSearchBraveAPIKey:
                return clearWebSearchSecret(
                    ref: WebSearchKeychainRef.apiKey(for: .brave),
                    operation: .clearBraveAPIKey
                )

            case let .setWebSearchSearXNGBearerToken(value):
                state.webSearchSearXNGBearerToken = value
                state.webSearchSecretError = nil
                return .none

            case .saveWebSearchSearXNGBearerToken:
                let secret = state.webSearchSearXNGBearerToken.trimmingCharacters(in: .whitespacesAndNewlines)
                guard secret.isEmpty == false else { return .none }
                return saveWebSearchSecret(
                    secret,
                    ref: WebSearchKeychainRef.searxngBearerToken,
                    operation: .saveSearXNGBearerToken
                )

            case .clearWebSearchSearXNGBearerToken:
                return clearWebSearchSecret(
                    ref: WebSearchKeychainRef.searxngBearerToken,
                    operation: .clearSearXNGBearerToken
                )

            case let .webSearchSecretOperationResponse(operation, .success(hasSecret)):
                state.webSearchSecretError = nil
                switch operation {
                case .saveBraveAPIKey, .clearBraveAPIKey:
                    state.hasStoredBraveAPIKey = hasSecret
                    state.webSearchBraveAPIKey = ""
                case .saveSearXNGBearerToken, .clearSearXNGBearerToken:
                    state.hasStoredSearXNGBearerToken = hasSecret
                    state.webSearchSearXNGBearerToken = ""
                }
                return .none

            case let .webSearchSecretOperationResponse(_, .failure(error)):
                state.webSearchSecretError = error
                return .none

            case .reloadMCPConfig:
                return .run { [mcpConfigFileClient] send in
                    do {
                        let snapshot = try await mcpConfigFileClient.reload()
                        await send(.reloadMCPConfigResponse(.success(snapshot)))
                    } catch {
                        await send(.reloadMCPConfigResponse(.failure(AppError.from(error))))
                    }
                }

            case let .reloadMCPConfigResponse(.success(snapshot)):
                state.mcpConfigFileURL = snapshot.fileURL
                state.mcpConfigError = nil
                return .none

            case let .reloadMCPConfigResponse(.failure(error)):
                state.mcpConfigError = error
                return .none

            case .editMCPConfig:
                return .run { [mcpConfigFileClient] send in
                    do {
                        try await mcpConfigFileClient.openInDefaultEditor()
                        await send(.editMCPConfigSucceeded)
                    } catch {
                        await send(.editMCPConfigFailed(AppError.from(error)))
                    }
                }

            case .editMCPConfigSucceeded:
                return .none

            case let .editMCPConfigFailed(error):
                state.mcpConfigError = error
                return .none
            }
        }
    }
}

extension ToolsSettingsFeature {
    struct WebSearchSettingsPayload: Equatable, Sendable {
        var providerKind: WebSearchProviderKind
        var searxngBaseURL: String
        var searxngAuthMode: SearXNGAuthMode
        var hasStoredBraveAPIKey: Bool
        var hasStoredSearXNGBearerToken: Bool
    }

    enum WebSearchSecretOperation: Equatable, Sendable {
        case saveBraveAPIKey
        case clearBraveAPIKey
        case saveSearXNGBearerToken
        case clearSearXNGBearerToken
    }

    private func saveWebSearchSecret(
        _ secret: String,
        ref: String,
        operation: WebSearchSecretOperation
    ) -> Effect<Action> {
        .run { [secretsClient] send in
            do {
                try await secretsClient.setSecret(secret, ref)
                await send(.webSearchSecretOperationResponse(operation, .success(true)))
            } catch {
                await send(.webSearchSecretOperationResponse(operation, .failure(AppError.from(error))))
            }
        }
    }

    private func clearWebSearchSecret(
        ref: String,
        operation: WebSearchSecretOperation
    ) -> Effect<Action> {
        .run { [secretsClient] send in
            do {
                try await secretsClient.deleteSecret(ref)
                await send(.webSearchSecretOperationResponse(operation, .success(false)))
            } catch {
                await send(.webSearchSecretOperationResponse(operation, .failure(AppError.from(error))))
            }
        }
    }
}
