import MCP
import SwiftUI

struct MCPServerRowView: View {
    let row: MCPToolSourceRow
    /// The row's tools with their availability; computed across all rows of the catalog.
    let tools: [MCPToolEntry]
    let setEnabled: @MainActor (Bool) -> Void
    let signIn: @MainActor () -> Void
    let signOut: @MainActor () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            header

            if case .ready = row.state, tools.isEmpty == false {
                DisclosureGroup("Tools") {
                    ForEach(tools, id: \.advertisedName) { entry in
                        toolRow(entry)
                    }
                }
                .font(.footnote)
            }
        }
        .padding(.vertical, 4)
    }

    private var header: some View {
        HStack(spacing: 10) {
            statusIndicator

            VStack(alignment: .leading, spacing: 2) {
                Text(row.serverName)
                    .font(.headline)

                Text(statusDescription)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 12)

            if case let .failed(appError) = row.state {
                HelpButton(
                    accessibilityLabel: "\(row.serverName) error details",
                    sheetHeight: 220,
                    systemImage: "questionmark.circle",
                    imageScale: .large
                ) {
                    Text(appError.summary)
                        .font(.headline)

                    if let recovery = appError.recovery, recovery.isEmpty == false {
                        Text(recovery)
                            .foregroundStyle(.secondary)
                    }

                    if let debugDetails = appError.debugDetails, debugDetails.isEmpty == false {
                        Text(debugDetails)
                            .font(.footnote.monospaced())
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                }
            }

            if row.canSignIn {
                Button("Sign in", action: signIn)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            } else if row.canSignOut {
                Button("Sign out", action: signOut)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }

            Toggle(
                "Enabled",
                isOn: Binding(
                    get: { row.state != .disabled },
                    set: setEnabled
                )
            )
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.small)
            .accessibilityLabel("\(row.serverName) enabled")
        }
    }

    private func toolRow(_ entry: MCPToolEntry) -> some View {
        HStack(spacing: 8) {
            Text(entry.tool.name)
                .font(.footnote.monospaced())
                .foregroundStyle(entry.availability == .advertised ? .primary : .secondary)

            Spacer(minLength: 8)

            if let reason = unavailableReason(entry.availability) {
                Text(reason)
                    .font(.footnote)
                    .foregroundStyle(.orange)
            }
        }
    }

    private func unavailableReason(_ availability: MCPToolAvailability) -> String? {
        switch availability {
        case .advertised:
            return nil
        case .invalidName:
            return "Not offered: invalid name"
        case .nameConflict:
            return "Not offered: name conflict"
        }
    }

    @ViewBuilder
    private var statusIndicator: some View {
        switch row.state {
        case .ready:
            statusImage(
                "checkmark.circle.fill",
                title: "Ready",
                tint: .green
            )
        case .notAuthorized:
            statusImage(
                "person.crop.circle.badge.exclamationmark",
                title: "Sign in required",
                tint: .orange
            )
        case .failed:
            statusImage(
                "exclamationmark.circle.fill",
                title: "Error",
                tint: .red
            )
        case .disabled:
            statusImage(
                "pause.circle",
                title: "Disabled",
                tint: .secondary
            )
        case .loading:
            ProgressView()
                .controlSize(.small)
                .frame(width: 16, height: 16)
                .help("Loading")
                .accessibilityLabel("Loading")
        }
    }

    private var statusDescription: String {
        switch row.state {
        case .disabled:
            return "Disabled"
        case .loading:
            return "Inspecting…"
        case let .ready(tools, access):
            let toolCount = tools.count == 1 ? "1 tool" : "\(tools.count) tools"
            switch access {
            case .public:
                return "\(toolCount) · Public access"
            case .signedIn:
                return "\(toolCount) · Signed in"
            }
        case .notAuthorized:
            return "Sign in required"
        case let .failed(appError):
            return appError.summary
        }
    }

    private func statusImage(
        _ systemImage: String,
        title: String,
        tint: Color
    ) -> some View {
        Image(systemName: systemImage)
            .foregroundStyle(tint)
            .frame(width: 16, height: 16)
            .help(title)
            .accessibilityLabel(title)
    }
}

#if DEBUG
    #Preview("MCP server rows") {
        let snapshot = MCPToolCatalogSnapshot.previewSample
        let entries = Dictionary(grouping: snapshot.toolEntries, by: \.serverName)
        Form {
            ForEach(snapshot.rows, id: \.serverName) { row in
                MCPServerRowView(
                    row: row,
                    tools: entries[row.serverName] ?? [],
                    setEnabled: { _ in },
                    signIn: {},
                    signOut: {}
                )
            }
        }
        .formStyle(.grouped)
    }

    extension MCPToolCatalogSnapshot {
        /// Ready (with an invalid and a conflicting tool name), disabled, notAuthorized, and failed rows.
        static var previewSample: Self {
            func row(_ serverName: String, _ state: MCPToolSourceRowState) -> MCPToolSourceRow {
                var row = MCPToolSourceRow(
                    inspecting: MCPToolSourceDescriptor(
                        serverName: serverName,
                        config: MCPRemoteServerConfig(url: URL(string: "https://\(serverName).example.com")!)
                    )
                )
                row.state = state
                return row
            }
            func tool(_ name: String) -> Tool {
                Tool(name: name, description: nil, inputSchema: [:])
            }
            return Self(
                configFileURL: nil,
                configError: nil,
                rows: [
                    row("github", .ready(
                        tools: [tool("search_code"), tool("open pull request"), tool("issues__list")],
                        access: .signedIn
                    )),
                    row("github__issues", .ready(tools: [tool("list")], access: .public)),
                    row("jira", .disabled),
                    row("linear", .notAuthorized),
                    row("sentry", .failed(AppError(code: .mcp(.toolsListFailed))))
                ]
            )
        }
    }
#endif
