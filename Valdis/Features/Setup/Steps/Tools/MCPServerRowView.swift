import SwiftUI

struct MCPServerRowView: View {
    let row: MCPToolSourceRow
    let signIn: () -> Void
    let signOut: () -> Void

    var body: some View {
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
        }
        .padding(.vertical, 4)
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
