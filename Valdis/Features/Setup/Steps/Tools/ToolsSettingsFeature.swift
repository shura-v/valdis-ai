import ComposableArchitecture
import Foundation

@Reducer
struct ToolsSettingsFeature {
    @ObservableState
    struct State: Equatable {
        var useTools: Bool = true
        var enabledLocalToolIDs: Set<String> = []
        var useServerTools: Bool = false
        var mcpServersJSONDraft: String = ""
        var savedMcpServersJSON: String = ""
        var hasLoadedSettings = false
        var locationAuthorizationStatus: LocationAuthorizationStatus = .denied

        var mcpValidationMessage: String? {
            let trimmed = mcpServersJSONDraft.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.isEmpty == false else { return nil }

            guard let data = trimmed.data(using: .utf8) else {
                return "MCP JSON must be valid UTF-8 text."
            }

            do {
                _ = try JSONSerialization.jsonObject(with: data)
                return nil
            } catch {
                return "Invalid JSON format."
            }
        }

        var canSaveMcpServersJSON: Bool {
            mcpValidationMessage == nil && mcpServersJSONDraft != savedMcpServersJSON
        }

        var locationPermissionWarning: String? {
            guard enabledLocalToolIDs.contains(ToolDefinitionCatalog.nearbyPlaces.id) else { return nil }

            switch locationAuthorizationStatus {
            case .authorized:
                return nil
            case .denied:
                return "Location access is denied. Allow it in System Settings to use this tool."
            }
        }

        var shouldShowLocationSystemSettingsButton: Bool {
            guard enabledLocalToolIDs.contains(ToolDefinitionCatalog.nearbyPlaces.id) else { return false }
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
        var mcpServersJSON: String
    }

    @CasePathable
    enum Action: Equatable {
        case task
        case appSettingsChanged(AppSettingsSnapshot)
        case setUseTools(Bool)
        case setLocalToolEnabled(String, Bool)
        case setUseServerTools(Bool)
        case setMcpServersJSONDraft(String)
        case saveMcpServersJSON
        case locationAuthorizationStatusChanged(LocationAuthorizationStatus)
    }

    @Dependency(\.appSettingsClient)
    private var appSettingsClient
    @Dependency(\.locationAuthorization)
    private var locationAuthorization

    private enum CancelID: Hashable {
        case locationAuthorizationObservation
    }

    var body: some ReducerOf<Self> {
        Reduce { state, action in
            switch action {
            case .task:
                return .run { [locationAuthorization] send in
                    for await status in locationAuthorization.observe() {
                        await send(.locationAuthorizationStatusChanged(status))
                    }
                }
                .cancellable(id: CancelID.locationAuthorizationObservation, cancelInFlight: true)

            case let .appSettingsChanged(snapshot):
                state.useTools = snapshot.useTools
                state.enabledLocalToolIDs = Set(snapshot.enabledLocalTools)
                state.useServerTools = snapshot.useServerTools

                if state.hasLoadedSettings == false || state.mcpServersJSONDraft == state.savedMcpServersJSON {
                    state.mcpServersJSONDraft = snapshot.mcpServersJSON
                }

                state.savedMcpServersJSON = snapshot.mcpServersJSON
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
                    id == ToolDefinitionCatalog.nearbyPlaces.id &&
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

            case let .setMcpServersJSONDraft(value):
                state.mcpServersJSONDraft = value
                return .none

            case .saveMcpServersJSON:
                guard state.canSaveMcpServersJSON else { return .none }
                let draft = state.mcpServersJSONDraft
                state.savedMcpServersJSON = draft
                return .run { [appSettingsClient] _ in
                    await appSettingsClient.setMcpServersJSON(draft)
                }
            }
        }
    }
}
