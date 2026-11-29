import ComposableArchitecture
import Foundation
import SwiftUI

private enum ToolsSetupTab: Hashable {
    case localTools
    case webSearch
    #if os(macOS)
        case mcp
    #endif
}

struct ToolsSetupView: View {
    private struct LocalTool: Identifiable {
        let id: String
        let title: String
        let description: String
        let permissionHint: String?
    }

    #if os(macOS)
        @EnvironmentObject private var capabilityStore: StoreOf<CapabilityStore>
    #endif
    private let appSettingsStore: StoreOf<AppSettingsFeature>
    private let store: StoreOf<ToolsSettingsFeature>
    @Dependency(\.systemSettingsClient) private var systemSettingsClient
    @State private var selectedTab: ToolsSetupTab = .localTools

    init(
        appSettingsStore: StoreOf<AppSettingsFeature>,
        store: StoreOf<ToolsSettingsFeature>
    ) {
        self.appSettingsStore = appSettingsStore
        self.store = store
    }

    var body: some View {
        SetupContainerView(title: "Tools") {
            VStack(spacing: 0) {
                tabPicker
                    .padding(.horizontal, 16)
                    #if os(iOS)
                        .padding(.bottom, 16)
                    #else
                        .padding(.top, 16)
                    #endif

                Form {
                    switch selectedTab {
                    case .localTools:
                        localToolsSection
                    case .webSearch:
                        webSearchSection
                    #if os(macOS)
                        case .mcp:
                            mcpServersSection
                    #endif
                    }

                    #if os(iOS)
                        Section(footer: footer) {
                            EmptyView()
                        }
                    #endif
                }
                .styledForm()
            }
            #if os(macOS)
                footer
            #endif
        }
        .task(id: appSettingsSnapshot) {
            await store.send(.appSettingsChanged(appSettingsSnapshot)).finish()
        }
        .task {
            await store.send(.task).finish()
        }
    }

    private var tabPicker: some View {
        Picker("", selection: $selectedTab) {
            Text("Local tools")
                .tag(ToolsSetupTab.localTools)
            Text("Web Search")
                .tag(ToolsSetupTab.webSearch)
            #if os(macOS)
                Text("MCP")
                    .tag(ToolsSetupTab.mcp)
            #endif
        }
        .pickerStyle(.segmented)
    }

    private var footer: some View {
        #if os(iOS)
            SetupFormFooterView {
                footerText
            }
        #else
            SetupFooterView {
                footerText
            }
        #endif
    }

    private var footerText: some View {
        SetupFooterText(
            "Tools are optional. Without them, \(AppEnvironment.shared.appName) can still think very hard; with them, it can also check the clock and peek outside."
        )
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

    private var webSearchSection: some View {
        Section {
            Toggle("Use Web Search", isOn: webSearchEnabledBinding)

            Picker("Provider", selection: webSearchProviderBinding) {
                ForEach(WebSearchProviderKind.allCases) { provider in
                    Text(provider.displayName).tag(provider)
                }
            }
            .pickerStyle(.segmented)

            switch store.webSearchProviderKind {
            case .brave:
                braveSearchSettings
            case .searxng:
                searxngSettings
            }

            if let appError = store.webSearchSecretError {
                Label(appError.userFacingMessage, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(.red)
            }

            webSearchTestStatus
        } header: {
            HStack(spacing: 6) {
                Text("Web Search")
                HelpButton(accessibilityLabel: "Web Search help", sheetHeight: 180) {
                    Text("Configure a SearXNG endpoint or Brave Search API for web search tools.")
                    Link("Web Search setup", destination: URL(string: "https://valdis.app/web-search")!)
                }
            }
        }
    }

    @ViewBuilder
    private var braveSearchSettings: some View {
        secretField(
            title: "API key",
            text: webSearchBraveAPIKeyBinding,
            hasStoredSecret: store.hasStoredBraveAPIKey
        )

        secretControls(
            hasStoredSecret: store.hasStoredBraveAPIKey,
            hasDraftSecret: store.webSearchBraveAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
                .isEmpty == false,
            saveAction: .saveWebSearchBraveAPIKey,
            clearAction: .clearWebSearchBraveAPIKey
        )
    }

    @ViewBuilder
    private var searxngSettings: some View {
        TextField("Base URL", text: webSearchSearXNGBaseURLBinding)
            #if os(iOS)
            .keyboardType(.URL)
            .textInputAutocapitalization(.never)
            #endif
            .textContentType(.URL)

        Picker("Auth", selection: webSearchSearXNGAuthModeBinding) {
            ForEach(SearXNGAuthMode.allCases) { mode in
                Text(mode.displayName).tag(mode)
            }
        }
        .pickerStyle(.segmented)

        if store.webSearchSearXNGAuthMode == .bearer {
            secretField(
                title: "Bearer token",
                text: webSearchSearXNGBearerTokenBinding,
                hasStoredSecret: store.hasStoredSearXNGBearerToken
            )

            secretControls(
                hasStoredSecret: store.hasStoredSearXNGBearerToken,
                hasDraftSecret: store.webSearchSearXNGBearerToken
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .isEmpty == false,
                saveAction: .saveWebSearchSearXNGBearerToken,
                clearAction: .clearWebSearchSearXNGBearerToken
            )
        } else {
            webSearchTestControls
        }
    }

    private func secretField(
        title: String,
        text: Binding<String>,
        hasStoredSecret: Bool
    ) -> some View {
        HStack(spacing: 8) {
            SecureField(title, text: text)
                .textContentType(.password)

            if hasStoredSecret {
                HelpButton(
                    accessibilityLabel: "\(title) stored in Keychain",
                    systemImage: "checkmark.circle.fill"
                ) {
                    Text("Stored in Keychain.")
                }
            }
        }
    }

    private func secretControls(
        hasStoredSecret: Bool,
        hasDraftSecret: Bool,
        saveAction: ToolsSettingsFeature.Action,
        clearAction: ToolsSettingsFeature.Action
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    secretActionButtons(
                        hasStoredSecret: hasStoredSecret,
                        hasDraftSecret: hasDraftSecret,
                        saveAction: saveAction,
                        clearAction: clearAction
                    )
                }

                VStack(alignment: .leading, spacing: 10) {
                    secretActionButtons(
                        hasStoredSecret: hasStoredSecret,
                        hasDraftSecret: hasDraftSecret,
                        saveAction: saveAction,
                        clearAction: clearAction
                    )
                }
            }
        }
    }

    @ViewBuilder
    private func secretActionButtons(
        hasStoredSecret: Bool,
        hasDraftSecret: Bool,
        saveAction: ToolsSettingsFeature.Action,
        clearAction: ToolsSettingsFeature.Action
    ) -> some View {
        Button("Save") {
            store.send(saveAction)
        }
        .buttonStyle(.borderedProminent)
        .disabled(hasDraftSecret == false)

        Button("Clear") {
            store.send(clearAction)
        }
        .buttonStyle(.bordered)
        .disabled(hasStoredSecret == false && hasDraftSecret == false)

        webSearchTestControls
    }

    @ViewBuilder
    private var webSearchTestControls: some View {
        if store.canTestWebSearch {
            Button {
                store.send(.testWebSearch)
            } label: {
                Text("Test connection")
                    .fixedSize()
            }
            .buttonStyle(.bordered)
            .accessibilityLabel("Test Web Search")
            .disabled(store.webSearchTestStatus == .running)
        }
    }

    @ViewBuilder
    private var webSearchTestStatus: some View {
        switch store.webSearchTestStatus {
        case .idle:
            EmptyView()
        case .running:
            Label("Checking if llama has internet…", systemImage: "clock")
                .font(.footnote)
                .foregroundStyle(.secondary)
        case let .success(resultCount):
            Label(
                resultCount == 0 ? "Llama has internet. No results returned." : "Llama has internet.",
                systemImage: "checkmark.circle.fill"
            )
            .font(.footnote)
            .foregroundStyle(.secondary)
        case let .failure(appError):
            Label(appError.userFacingMessage, systemImage: "exclamationmark.triangle.fill")
                .font(.footnote)
                .foregroundStyle(.red)
        }
    }

    #if os(macOS)
        private var serverToolsSection: some View {
            Section("Server tools") {
                Toggle("Use server tools", isOn: useServerToolsBinding)

                Text("Allows the selected server runtime to supply its tools.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }

        @ViewBuilder
        private var mcpServersSection: some View {
            if mcpRuntimeSelection == .server {
                serverToolsSection
            }

            localMCPToolSourcesSection
        }

        private var localMCPToolSourcesSection: some View {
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

                    if let fileURL = store.mcpCatalog.configFileURL {
                        HelpButton(accessibilityLabel: "mcp.json file location", sheetHeight: 220) {
                            Text("mcp.json location")
                            Text(fileURL.path)
                                .font(.footnote.monospaced())
                                .textSelection(.enabled)
                        }
                    }
                }

                if let appError = store.mcpCatalog.configError {
                    Label(appError.userFacingMessage, systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(.red)
                }

                let toolEntries = Dictionary(grouping: store.mcpCatalog.toolEntries, by: \.serverName)
                ForEach(store.mcpCatalog.rows, id: \.serverName) { row in
                    MCPServerRowView(
                        row: row,
                        tools: toolEntries[row.serverName] ?? [],
                        setEnabled: { isEnabled in
                            store.send(.setMCPToolSourceEnabled(serverName: row.serverName, isEnabled: isEnabled))
                        },
                        signIn: {
                            store.send(.signInMCPToolSource(serverName: row.serverName))
                        },
                        signOut: {
                            store.send(.signOutMCPToolSource(serverName: row.serverName))
                        }
                    )
                }
            } header: {
                Text("Local MCP sources")
            } footer: {
                if store.mcpCatalog.configError == nil {
                    VStack(alignment: .leading, spacing: 6) {
                        if mcpRuntimeSelection == .server {
                            Text(
                                "Local MCP sources stay configured on this client and become active when you select a local runtime."
                            )
                        } else {
                            Text("Configure remote MCP sources in mcp.json.")
                        }
                        Link("MCP documentation", destination: AppEnvironment.shared.mcpHelpLink)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
            .disabled(mcpRuntimeSelection == .server)
            .opacity(mcpRuntimeSelection == .server ? 0.303 : 1)
        }

        private var mcpRuntimeSelection: MCPRuntimeSelection {
            if capabilityStore.state.entry(for: .llm).provider?.kind == .serverBacked {
                return .server
            }
            return .local
        }
    #endif

    private var appSettingsSnapshot: ToolsSettingsFeature.AppSettingsSnapshot {
        ToolsSettingsFeature.AppSettingsSnapshot(
            enabledLocalTools: appSettingsStore.enabledLocalTools,
            useServerTools: appSettingsStore.useServerTools,
            webSearchEnabled: appSettingsStore.webSearchEnabled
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

    #if os(macOS)
        private var useServerToolsBinding: Binding<Bool> {
            Binding(
                get: { store.useServerTools },
                set: { store.send(.setUseServerTools($0)) }
            )
        }
    #endif

    private var webSearchProviderBinding: Binding<WebSearchProviderKind> {
        Binding(
            get: { store.webSearchProviderKind },
            set: { store.send(.setWebSearchProviderKind($0)) }
        )
    }

    private var webSearchEnabledBinding: Binding<Bool> {
        Binding(
            get: { store.webSearchEnabled },
            set: { store.send(.setWebSearchEnabled($0)) }
        )
    }

    private var webSearchSearXNGBaseURLBinding: Binding<String> {
        Binding(
            get: { store.webSearchSearXNGBaseURL },
            set: { store.send(.setWebSearchSearXNGBaseURL($0)) }
        )
    }

    private var webSearchSearXNGAuthModeBinding: Binding<SearXNGAuthMode> {
        Binding(
            get: { store.webSearchSearXNGAuthMode },
            set: { store.send(.setWebSearchSearXNGAuthMode($0)) }
        )
    }

    private var webSearchBraveAPIKeyBinding: Binding<String> {
        Binding(
            get: { store.webSearchBraveAPIKey },
            set: { store.send(.setWebSearchBraveAPIKey($0)) }
        )
    }

    private var webSearchSearXNGBearerTokenBinding: Binding<String> {
        Binding(
            get: { store.webSearchSearXNGBearerToken },
            set: { store.send(.setWebSearchSearXNGBearerToken($0)) }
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
