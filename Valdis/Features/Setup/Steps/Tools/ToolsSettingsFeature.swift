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
        var mcpRuntimeSelection: MCPRuntimeSelection = .local
        var hasResolvedMCPRuntimeSelection = false
        var mcpToolSourceRows: [MCPToolSourceRow] = []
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
        case mcpRuntimeSelectionChanged(MCPRuntimeSelection)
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
        case reloadMCPConfigResponse(Result<MCPConfigFileSnapshot, AppError>)
        case mcpToolSourceResponse(
            serverName: String,
            inspectionID: UUID,
            result: Result<MCPToolSourceInspection, AppError>
        )
        case signInMCPToolSource(serverName: String)
        case signOutMCPToolSource(serverName: String)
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
    @Dependency(\.mcpToolSourceClient)
    private var mcpToolSourceClient
    @Dependency(\.webSearchClient)
    private var webSearchClient
    @Dependency(\.clientToolCatalogInvalidation)
    private var clientToolCatalogInvalidation
    @Dependency(\.uuid)
    private var uuid

    private enum CancelID: Hashable {
        case locationAuthorizationObservation
        case webSearchTest
        case mcpReload
        case mcpToolSource(String)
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
                    .send(.loadWebSearchSettings)
                )

            case let .appSettingsChanged(snapshot):
                state.enabledLocalToolIDs = Set(snapshot.enabledLocalTools)
                state.useServerTools = snapshot.useServerTools
                state.webSearchEnabled = snapshot.webSearchEnabled
                state.hasLoadedSettings = true
                return .none

            case let .mcpRuntimeSelectionChanged(selection):
                let hadSelection = state.hasResolvedMCPRuntimeSelection
                let previousSelection = state.mcpRuntimeSelection
                guard hadSelection == false || previousSelection != selection else {
                    return .none
                }

                let rows = state.mcpToolSourceRows
                state.mcpRuntimeSelection = selection
                state.hasResolvedMCPRuntimeSelection = true

                switch selection {
                case .local:
                    return .send(.reloadMCPConfig)
                case .server:
                    state.mcpToolSourceRows = replacingInspectionIDs(in: rows)
                    return .merge(
                        .cancel(id: CancelID.mcpReload),
                        cancelMCPToolSourceEffects(for: rows)
                    )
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
                guard state.hasResolvedMCPRuntimeSelection,
                      state.mcpRuntimeSelection == .local else {
                    return .none
                }
                let rows = state.mcpToolSourceRows
                state.mcpConfigError = nil
                state.mcpToolSourceRows = replacingInspectionIDs(in: rows)
                return .merge(
                    cancelMCPToolSourceEffects(for: rows),
                    reloadMCPConfigEffect()
                )

            case let .reloadMCPConfigResponse(.success(snapshot)):
                guard state.mcpRuntimeSelection == .local else {
                    return .none
                }
                let descriptors = Self.mcpToolSourceDescriptors(from: snapshot)
                let rows = descriptors.map {
                    MCPToolSourceRow(inspecting: $0, inspectionID: uuid.next())
                }
                state.mcpConfigFileURL = snapshot.fileURL
                state.mcpConfigError = nil
                state.mcpToolSourceRows = rows
                return inspectMCPToolSources(rows)

            case let .reloadMCPConfigResponse(.failure(error)):
                guard state.mcpRuntimeSelection == .local else {
                    return .none
                }
                state.mcpConfigError = error
                state.mcpToolSourceRows = []
                return .none

            case let .mcpToolSourceResponse(serverName, inspectionID, result):
                guard state.mcpRuntimeSelection == .local,
                      let rowIndex = state.mcpToolSourceRows.firstIndex(where: {
                          $0.serverName == serverName && $0.inspectionID == inspectionID
                      }) else {
                    return .none
                }

                switch result {
                case let .success(.ready(tools, access)):
                    state.mcpToolSourceRows[rowIndex].state = .ready(
                        tools: tools,
                        access: access
                    )
                case .success(.authorizationRequired):
                    state.mcpToolSourceRows[rowIndex].state = .notAuthorized
                case let .failure(error):
                    if error.code == .mcp(.authorizationCancelled) {
                        state.mcpToolSourceRows[rowIndex].state = .notAuthorized
                    } else {
                        state.mcpToolSourceRows[rowIndex].state = .failed(error)
                    }
                }
                return .none

            case let .signInMCPToolSource(serverName):
                guard state.mcpRuntimeSelection == .local,
                      let rowIndex = state.mcpToolSourceRows.firstIndex(where: {
                          $0.serverName == serverName
                      }),
                      state.mcpToolSourceRows[rowIndex].canSignIn else {
                    return .none
                }
                let row = MCPToolSourceRow(
                    inspecting: state.mcpToolSourceRows[rowIndex].descriptor,
                    inspectionID: uuid.next()
                )
                state.mcpToolSourceRows[rowIndex] = row
                return signInMCPToolSourceEffect(row)

            case let .signOutMCPToolSource(serverName):
                guard state.mcpRuntimeSelection == .local,
                      let rowIndex = state.mcpToolSourceRows.firstIndex(where: {
                          $0.serverName == serverName
                      }),
                      state.mcpToolSourceRows[rowIndex].canSignOut else {
                    return .none
                }
                let row = MCPToolSourceRow(
                    inspecting: state.mcpToolSourceRows[rowIndex].descriptor,
                    inspectionID: uuid.next()
                )
                state.mcpToolSourceRows[rowIndex] = row
                return signOutMCPToolSourceEffect(row)

            case .editMCPConfig:
                guard state.mcpRuntimeSelection == .local else {
                    return .none
                }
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
    enum MCPRuntimeSelection: Hashable, Sendable {
        case local
        case server
    }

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

    private static func mcpToolSourceDescriptors(
        from snapshot: MCPConfigFileSnapshot
    ) -> [MCPToolSourceDescriptor] {
        snapshot.config.servers
            .map { serverName, config in
                MCPToolSourceDescriptor(serverName: serverName, config: config)
            }
            .sorted { $0.serverName < $1.serverName }
    }

    private func replacingInspectionIDs(
        in rows: [MCPToolSourceRow]
    ) -> [MCPToolSourceRow] {
        rows.map { row in
            var replacement = MCPToolSourceRow(
                inspecting: row.descriptor,
                inspectionID: uuid.next()
            )
            replacement.state = row.state
            return replacement
        }
    }

    private func reloadMCPConfigEffect() -> Effect<Action> {
        .run { [mcpConfigFileClient, mcpToolSourceClient] send in
            do {
                let snapshot = try await mcpConfigFileClient.reload()
                try Task.checkCancellation()
                let descriptors = Self.mcpToolSourceDescriptors(from: snapshot)
                await mcpToolSourceClient.reconcileAuthorization(descriptors)
                try Task.checkCancellation()
                await send(.reloadMCPConfigResponse(.success(snapshot)))
            } catch is CancellationError {
                return
            } catch {
                guard Task.isCancelled == false else { return }
                await send(.reloadMCPConfigResponse(.failure(AppError.from(error))))
            }
        }
        .cancellable(id: CancelID.mcpReload, cancelInFlight: true)
    }

    private func inspectMCPToolSources(
        _ rows: [MCPToolSourceRow]
    ) -> Effect<Action> {
        .merge(rows.map(inspectMCPToolSourceEffect))
    }

    private func inspectMCPToolSourceEffect(
        _ row: MCPToolSourceRow
    ) -> Effect<Action> {
        .run { [mcpToolSourceClient] send in
            let result: Result<MCPToolSourceInspection, AppError>
            do {
                let inspection = try await mcpToolSourceClient.inspect(row.descriptor)
                try Task.checkCancellation()
                result = .success(inspection)
            } catch is CancellationError {
                return
            } catch {
                guard Task.isCancelled == false else { return }
                result = .failure(AppError.from(error))
            }
            await send(
                .mcpToolSourceResponse(
                    serverName: row.serverName,
                    inspectionID: row.inspectionID,
                    result: result
                )
            )
        }
        .cancellable(
            id: CancelID.mcpToolSource(row.serverName),
            cancelInFlight: true
        )
    }

    private func signInMCPToolSourceEffect(
        _ row: MCPToolSourceRow
    ) -> Effect<Action> {
        .run { [mcpToolSourceClient] send in
            let result: Result<MCPToolSourceInspection, AppError>
            do {
                let inspection = try await mcpToolSourceClient.signIn(row.descriptor)
                try Task.checkCancellation()
                result = .success(inspection)
            } catch is CancellationError {
                return
            } catch {
                guard Task.isCancelled == false else { return }
                result = .failure(AppError.from(error))
            }
            await send(
                .mcpToolSourceResponse(
                    serverName: row.serverName,
                    inspectionID: row.inspectionID,
                    result: result
                )
            )
        }
        .cancellable(
            id: CancelID.mcpToolSource(row.serverName),
            cancelInFlight: true
        )
    }

    private func signOutMCPToolSourceEffect(
        _ row: MCPToolSourceRow
    ) -> Effect<Action> {
        .run { [mcpToolSourceClient] send in
            await mcpToolSourceClient.signOut(row.descriptor)
            guard Task.isCancelled == false else { return }

            let result: Result<MCPToolSourceInspection, AppError>
            do {
                let inspection = try await mcpToolSourceClient.inspect(row.descriptor)
                try Task.checkCancellation()
                result = .success(inspection)
            } catch is CancellationError {
                return
            } catch {
                guard Task.isCancelled == false else { return }
                result = .failure(AppError.from(error))
            }
            await send(
                .mcpToolSourceResponse(
                    serverName: row.serverName,
                    inspectionID: row.inspectionID,
                    result: result
                )
            )
        }
        .cancellable(
            id: CancelID.mcpToolSource(row.serverName),
            cancelInFlight: true
        )
    }

    private func cancelMCPToolSourceEffects(
        for rows: [MCPToolSourceRow]
    ) -> Effect<Action> {
        guard rows.isEmpty == false else { return .none }
        return .merge(
            rows.map { row in
                Effect<Action>.cancel(id: CancelID.mcpToolSource(row.serverName))
            }
        )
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
