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
        case reloadMCPConfig
        case reloadMCPConfigResponse(Result<MCPConfigFileSnapshot, AppError>)
        case editMCPConfig
        case editMCPConfigSucceeded
        case editMCPConfigFailed(AppError)
        case locationAuthorizationStatusChanged(LocationAuthorizationStatus)
    }

    @Dependency(\.appSettingsClient)
    private var appSettingsClient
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
