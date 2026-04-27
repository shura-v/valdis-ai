import ComposableArchitecture
import Foundation
import SwiftUI

struct ToolsSetupView: View {
    private struct LocalTool: Identifiable {
        let id: String
        let title: String
        let description: String
        let permissionHint: String?
    }

    @EnvironmentObject private var capabilityStore: StoreOf<CapabilityStore>
    private let appSettingsStore: StoreOf<AppSettingsFeature>
    private let store: StoreOf<ToolsSettingsFeature>
    @Dependency(\.systemSettingsClient) private var systemSettingsClient

    init(
        appSettingsStore: StoreOf<AppSettingsFeature>,
        store: StoreOf<ToolsSettingsFeature>
    ) {
        self.appSettingsStore = appSettingsStore
        self.store = store
    }

    var body: some View {
        SetupContainerView(title: "Tools") {
            Form {
                useToolsSection
                if store.useTools {
                    localToolsSection
//                    serverToolsSection
                    #if os(macOS)
//                    mcpServersSection
                    #endif
                }
            }
            .styledForm()
        }
        .task(id: appSettingsSnapshot) {
            await store.send(.appSettingsChanged(appSettingsSnapshot)).finish()
        }
        .task {
            await store.send(.task).finish()
        }
    }

    private var useToolsSection: some View {
        Section {
            Toggle("Use tools", isOn: useToolsBinding)

            Text("Gives \(AppEnvironment.shared.appName) a few extra hands 🪄")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var localToolsSection: some View {
        Section("Local tools") {
            ForEach(localTools) { tool in
                Toggle(tool.title, isOn: localToolBinding(for: tool.id))

                VStack(alignment: .leading, spacing: 6) {
                    Text(tool.description)
                    if let permissionHint = tool.permissionHint {
                        Text(permissionHint)
                    }
                    if tool.id == ClientToolRegistry.nearbyPlaces.id,
                        let warning = store.locationPermissionWarning
                    {
                        VStack(alignment: .leading, spacing: 8) {
                            Label(warning, systemImage: "exclamationmark.triangle.fill")
                                .foregroundStyle(.red)

                            if store.shouldShowLocationSystemSettingsButton {
                                Button("Open System Settings") {
                                    Task {
                                        await systemSettingsClient.open(.locationPrivacy)
                                    }
                                }
                                #if os(iOS)
                                .buttonStyle(.borderless)
                                #else
                                .buttonStyle(.bordered)
                                #endif
                            }
                        }
                    }
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var serverToolsSection: some View {
        Section("Server tools") {
            Toggle("Use server tools", isOn: useServerToolsBinding)
                .disabled(isServerToolsToggleEnabled == false)

            if isServerToolsToggleEnabled {
                Text("Allows the connected server to contribute its own tools.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Available when you’re connected to your Mac server.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .opacity(isServerToolsToggleEnabled ? 1 : 0.303)
    }

    private var mcpServersSection: some View {
        Section {
            HStack(spacing: 12) {
                Button("Edit mcp.json") {
                    store.send(.editMCPConfig)
                }
                .buttonStyle(.bordered)

                Button(action: {
                    store.send(.reloadMCPConfig)
                }) {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                if let fileURL = store.mcpConfigFileURL {
                    HelpButton(accessibilityLabel: "mcp.json file location", sheetHeight: 220) {
                        Text("mcp.json location")
                        Text(fileURL.path)
                            .font(.footnote.monospaced())
                            .textSelection(.enabled)
                    }
                }
            }

            if let appError = store.mcpConfigError {
                Label(appError.userFacingMessage, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
        } header: {
            Text("MCP servers")
        } footer: {
            if store.mcpConfigError == nil {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Valdis supports command-based MCP servers for advanced users.")
                    Text("The required runtime must already be installed on the system.")
                    Link("MCP documentation", destination: AppEnvironment.shared.mcpHelpLink)
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var isServerToolsToggleEnabled: Bool {
        capabilityStore.state.entry(for: .llm).provider?.kind == .serverBacked
    }

    private var appSettingsSnapshot: ToolsSettingsFeature.AppSettingsSnapshot {
        ToolsSettingsFeature.AppSettingsSnapshot(
            useTools: appSettingsStore.useTools,
            enabledLocalTools: appSettingsStore.enabledLocalTools,
            useServerTools: appSettingsStore.useServerTools
        )
    }

    private var localTools: [LocalTool] {
        [
            LocalTool(
                id: "current_date_time",
                title: "Date and Time",
                description: "Lets \(AppEnvironment.shared.appName) know what time it is right now.",
                permissionHint: nil
            ),
            LocalTool(
                id: "nearby_places",
                title: "Nearby Places",
                description:
                    "Lets \(AppEnvironment.shared.appName) find places near you when a request needs local context.",
                permissionHint: "You’ll need to confirm location permission."
            ),
        ]
    }

    private var useServerToolsBinding: Binding<Bool> {
        Binding(
            get: { store.useServerTools },
            set: { store.send(.setUseServerTools($0)) }
        )
    }

    private var useToolsBinding: Binding<Bool> {
        Binding(
            get: { store.useTools },
            set: { store.send(.setUseTools($0)) }
        )
    }

    private func localToolBinding(for id: String) -> Binding<Bool> {
        Binding(
            get: { store.enabledLocalToolIDs.contains(id) },
            set: { isEnabled in
                store.send(.setLocalToolEnabled(id, isEnabled))
            }
        )
    }
}
