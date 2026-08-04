import ComposableArchitecture
import Foundation

@Reducer
struct ToolsSettingsFeature {
    @ObservableState
    struct State: Equatable {
        var enabledLocalToolIDs: Set<String> = []
        var useServerTools: Bool = false
        var webSearchEnabled = false
        var hasLoadedSettings = false
        var locationAuthorizationStatus: LocationAuthorizationStatus = .denied
        var mcpConfigFileURL: URL?
        var mcpConfigError: AppError?
        #if os(macOS)
        var mcpServers: [MCPServerSnapshot] = []
        #endif
        var webSearchProviderKind: WebSearchProviderKind = .searxng
        var webSearchSearXNGBaseURL = ""
        var webSearchSearXNGAuthMode: SearXNGAuthMode = .none
        var webSearchBraveAPIKey = ""
        var webSearchSearXNGBearerToken = ""
        var hasStoredBraveAPIKey = false
        var hasStoredSearXNGBearerToken = false
        var webSearchSecretError: AppError?
        var webSearchTestStatus: WebSearchTestStatus = .idle

        var canTestWebSearch: Bool {
            switch webSearchProviderKind {
            case .brave:
                return hasStoredBraveAPIKey || webSearchBraveAPIKey
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .isEmpty == false
            case .searxng:
                let hasBaseURL = webSearchSearXNGBaseURL
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .isEmpty == false
                guard hasBaseURL else { return false }
                switch webSearchSearXNGAuthMode {
                case .none:
                    return true
                case .bearer:
                    return hasStoredSearXNGBearerToken || webSearchSearXNGBearerToken
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                        .isEmpty == false
                }
            }
        }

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
        var enabledLocalTools: [String]
        var useServerTools: Bool
        var webSearchEnabled: Bool
    }

    @CasePathable
    enum Action: Equatable {
        case task
        case appSettingsChanged(AppSettingsSnapshot)
        case setLocalToolEnabled(String, Bool)
        case setUseServerTools(Bool)
        case setWebSearchEnabled(Bool)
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
        case testWebSearch
        case webSearchTestResponse(Result<Int, AppError>)
        case reloadMCPConfig
        #if os(macOS)
        case reloadMCPConfigResponse(Result<MCPServersSnapshot, AppError>)
        #else
        case reloadMCPConfigResponse(Result<MCPConfigFileSnapshot, AppError>)
        #endif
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
    #if os(macOS)
    @Dependency(\.mcpServersClient)
    private var mcpServersClient
    #endif
    @Dependency(\.webSearchClient)
    private var webSearchClient
    @Dependency(\.clientToolCatalogInvalidation)
    private var clientToolCatalogInvalidation

    private enum CancelID: Hashable {
        case locationAuthorizationObservation
        case webSearchTest
        #if os(macOS)
        case mcpReload
        #endif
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
                state.enabledLocalToolIDs = Set(snapshot.enabledLocalTools)
                state.useServerTools = snapshot.useServerTools
                state.webSearchEnabled = snapshot.webSearchEnabled
                state.hasLoadedSettings = true
                return .none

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

            case let .setWebSearchEnabled(value):
                guard state.webSearchEnabled != value else { return .none }
                state.webSearchEnabled = value
                return .run { [appSettingsClient] _ in
                    await appSettingsClient.setWebSearchEnabled(value)
                }

            case .loadWebSearchSettings:
                return .run { [defaults, secretsClient] send in
                    let provider = defaults.getString(.webSearchProviderKind)
                        .flatMap(WebSearchProviderKind.init(rawValue:))
                        ?? .searxng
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
                state.webSearchTestStatus = .idle
                return .none

            case let .setWebSearchProviderKind(kind):
                guard state.webSearchProviderKind != kind else { return .none }
                state.webSearchProviderKind = kind
                state.webSearchTestStatus = .idle
                return .merge(
                    .cancel(id: CancelID.webSearchTest),
                    .run { [defaults] _ in
                        defaults.setString(kind.rawValue, .webSearchProviderKind)
                    }
                )

            case let .setWebSearchSearXNGBaseURL(value):
                state.webSearchSearXNGBaseURL = value
                state.webSearchTestStatus = .idle
                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                return .merge(
                    .cancel(id: CancelID.webSearchTest),
                    .run { [defaults] _ in
                        defaults.setString(trimmed.isEmpty ? nil : trimmed, .webSearchSearXNGBaseURL)
                    }
                )

            case let .setWebSearchSearXNGAuthMode(mode):
                guard state.webSearchSearXNGAuthMode != mode else { return .none }
                state.webSearchSearXNGAuthMode = mode
                state.webSearchTestStatus = .idle
                return .merge(
                    .cancel(id: CancelID.webSearchTest),
                    .run { [defaults] _ in
                        defaults.setString(mode.rawValue, .webSearchSearXNGAuthMode)
                    }
                )

            case let .setWebSearchBraveAPIKey(value):
                state.webSearchBraveAPIKey = value
                state.webSearchSecretError = nil
                state.webSearchTestStatus = .idle
                return .cancel(id: CancelID.webSearchTest)

            case .saveWebSearchBraveAPIKey:
                let secret = state.webSearchBraveAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
                guard secret.isEmpty == false else { return .none }
                state.webSearchTestStatus = .idle
                return .merge(
                    .cancel(id: CancelID.webSearchTest),
                    saveWebSearchSecret(
                        secret,
                        ref: WebSearchKeychainRef.apiKey(for: .brave),
                        operation: .saveBraveAPIKey
                    )
                )

            case .clearWebSearchBraveAPIKey:
                state.webSearchTestStatus = .idle
                return .merge(
                    .cancel(id: CancelID.webSearchTest),
                    clearWebSearchSecret(
                        ref: WebSearchKeychainRef.apiKey(for: .brave),
                        operation: .clearBraveAPIKey
                    )
                )

            case let .setWebSearchSearXNGBearerToken(value):
                state.webSearchSearXNGBearerToken = value
                state.webSearchSecretError = nil
                state.webSearchTestStatus = .idle
                return .cancel(id: CancelID.webSearchTest)

            case .saveWebSearchSearXNGBearerToken:
                let secret = state.webSearchSearXNGBearerToken.trimmingCharacters(in: .whitespacesAndNewlines)
                guard secret.isEmpty == false else { return .none }
                state.webSearchTestStatus = .idle
                return .merge(
                    .cancel(id: CancelID.webSearchTest),
                    saveWebSearchSecret(
                        secret,
                        ref: WebSearchKeychainRef.searxngBearerToken,
                        operation: .saveSearXNGBearerToken
                    )
                )

            case .clearWebSearchSearXNGBearerToken:
                state.webSearchTestStatus = .idle
                return .merge(
                    .cancel(id: CancelID.webSearchTest),
                    clearWebSearchSecret(
                        ref: WebSearchKeychainRef.searxngBearerToken,
                        operation: .clearSearXNGBearerToken
                    )
                )

            case let .webSearchSecretOperationResponse(operation, .success(hasSecret)):
                state.webSearchSecretError = nil
                state.webSearchTestStatus = .idle
                switch operation {
                case .saveBraveAPIKey, .clearBraveAPIKey:
                    state.hasStoredBraveAPIKey = hasSecret
                    state.webSearchBraveAPIKey = ""
                case .saveSearXNGBearerToken, .clearSearXNGBearerToken:
                    state.hasStoredSearXNGBearerToken = hasSecret
                    state.webSearchSearXNGBearerToken = ""
                }
                return .merge(
                    .cancel(id: CancelID.webSearchTest),
                    .run { [clientToolCatalogInvalidation] _ in
                        await clientToolCatalogInvalidation.invalidate()
                    }
                )

            case let .webSearchSecretOperationResponse(_, .failure(error)):
                state.webSearchSecretError = error
                return .none

            case .testWebSearch:
                guard state.canTestWebSearch else { return .none }
                let request = WebSearchRequest(
                    query: "Valdis",
                    resultLimit: 1,
                    settingsOverride: state.webSearchTestSettings,
                    secretOverrides: state.webSearchTestSecretOverrides
                )
                state.webSearchSecretError = nil
                state.webSearchTestStatus = .running
                return .run { [webSearchClient] send in
                    do {
                        let results = try await webSearchClient.search(request)
                        await send(.webSearchTestResponse(.success(results.count)))
                    } catch {
                        await send(.webSearchTestResponse(.failure(AppError.from(error))))
                    }
                }
                .cancellable(id: CancelID.webSearchTest, cancelInFlight: true)

            case let .webSearchTestResponse(.success(resultCount)):
                state.webSearchTestStatus = .success(resultCount: resultCount)
                return .none

            case let .webSearchTestResponse(.failure(error)):
                state.webSearchTestStatus = .failure(error)
                return .none

            case .reloadMCPConfig:
                #if os(macOS)
                state.mcpConfigError = nil
                state.mcpServers = state.mcpServers.map { server in
                    MCPServerSnapshot(
                        serverName: server.serverName,
                        isEnabled: server.isEnabled,
                        status: .loading
                    )
                }
                return .run { [mcpServersClient] send in
                    do {
                        try await mcpServersClient.reload { snapshot in
                            guard Task.isCancelled == false else { return }
                            await send(.reloadMCPConfigResponse(.success(snapshot)))
                        }
                    } catch {
                        guard Task.isCancelled == false else { return }
                        await send(.reloadMCPConfigResponse(.failure(AppError.from(error))))
                    }
                }
                .cancellable(id: CancelID.mcpReload, cancelInFlight: true)
                #else
                return .run { [mcpConfigFileClient] send in
                    do {
                        let snapshot = try await mcpConfigFileClient.reload()
                        await send(.reloadMCPConfigResponse(.success(snapshot)))
                    } catch {
                        await send(.reloadMCPConfigResponse(.failure(AppError.from(error))))
                    }
                }
                #endif

            case let .reloadMCPConfigResponse(.success(snapshot)):
                state.mcpConfigFileURL = snapshot.fileURL
                state.mcpConfigError = nil
                #if os(macOS)
                state.mcpServers = snapshot.servers
                #endif
                return .none

            case let .reloadMCPConfigResponse(.failure(error)):
                state.mcpConfigError = error
                #if os(macOS)
                state.mcpServers = []
                #endif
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
    enum WebSearchTestStatus: Equatable, Sendable {
        case idle
        case running
        case success(resultCount: Int)
        case failure(AppError)
    }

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

private extension ToolsSettingsFeature.State {
    var webSearchTestSettings: WebSearchSettings {
        WebSearchSettings(
            providerKind: webSearchProviderKind,
            searxngBaseURL: webSearchSearXNGBaseURL.trimmingCharacters(in: .whitespacesAndNewlines),
            searxngAuthMode: webSearchSearXNGAuthMode
        )
    }

    var webSearchTestSecretOverrides: [String: String] {
        switch webSearchProviderKind {
        case .brave:
            let secret = webSearchBraveAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
            guard secret.isEmpty == false else { return [:] }
            return [WebSearchKeychainRef.apiKey(for: .brave): secret]
        case .searxng:
            guard webSearchSearXNGAuthMode == .bearer else { return [:] }
            let token = webSearchSearXNGBearerToken.trimmingCharacters(in: .whitespacesAndNewlines)
            guard token.isEmpty == false else { return [:] }
            return [WebSearchKeychainRef.searxngBearerToken: token]
        }
    }
}
