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
    @ObservedObject private var appSettingsStore: StoreOf<AppSettingsFeature>
    @ObservedObject private var store: StoreOf<ToolsSettingsFeature>
    @Dependency(\.systemSettingsClient) private var systemSettingsClient

    init(
        appSettingsStore: StoreOf<AppSettingsFeature>,
        store: StoreOf<ToolsSettingsFeature>
    ) {
        self._appSettingsStore = ObservedObject(wrappedValue: appSettingsStore)
        self._store = ObservedObject(wrappedValue: store)
    }

    var body: some View {
        SetupContainerView(title: "Tools") {
            Form {
                useToolsSection
                if store.useTools {
                    localToolsSection
//                    serverToolsSection
//                    mcpServersSection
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
            SettingsMultilineTextEditor(
                text: mcpServersJSONDraftBinding,
                minHeight: 120,
                maxHeight: 280,
                textSize: .small
            )
            .disabled(usesServerToolsInCurrentContext)

            if usesServerToolsInCurrentContext {
                Text("MCP servers stay visible here, but they do not participate while Use server tools is enabled.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else if let validationMessage = store.mcpValidationMessage {
                Label(validationMessage, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(.red)
            }

            Button("Save MCP JSON") {
                store.send(.saveMcpServersJSON)
            }
            .buttonStyle(.bordered)
            .disabled(usesServerToolsInCurrentContext || store.canSaveMcpServersJSON == false)
        } header: {
            Text("MCP servers")
        } footer: {
            if usesServerToolsInCurrentContext == false, store.mcpValidationMessage == nil {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Valdis supports command-based MCP servers for advanced users.")
                    Text("The required runtime must already be installed on the system.")
                    Link("MCP documentation", destination: AppEnvironment.shared.mcpHelpLink)
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .disabled(usesServerToolsInCurrentContext)
        .opacity(usesServerToolsInCurrentContext ? 0.303 : 1)
    }

    private var isServerToolsToggleEnabled: Bool {
        capabilityStore.withState { state in
            state.entry(for: .llm).provider?.kind == .serverBacked
        }
    }

    private var usesServerToolsInCurrentContext: Bool {
        isServerToolsToggleEnabled ? store.useServerTools : false
    }

    private var appSettingsSnapshot: ToolsSettingsFeature.AppSettingsSnapshot {
        appSettingsStore.withState {
            ToolsSettingsFeature.AppSettingsSnapshot(
                useTools: $0.useTools,
                enabledLocalTools: $0.enabledLocalTools,
                useServerTools: $0.useServerTools,
                mcpServersJSON: $0.mcpServersJSON
            )
        }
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
            get: { usesServerToolsInCurrentContext },
            set: { store.send(.setUseServerTools($0)) }
        )
    }

    private var useToolsBinding: Binding<Bool> {
        Binding(
            get: { store.useTools },
            set: { store.send(.setUseTools($0)) }
        )
    }

    private var mcpServersJSONDraftBinding: Binding<String> {
        Binding(
            get: { store.mcpServersJSONDraft },
            set: { store.send(.setMcpServersJSONDraft($0)) }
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
