import SwiftUI

enum MCPServerRowStatus: Equatable, Sendable {
    case ready
    case failed(AppError)
    case loading
}

struct MCPServerRowView: View {
    let name: String
    let status: MCPServerRowStatus
    let isEnabled: Bool

    var body: some View {
        HStack(spacing: 10) {
            statusIndicator

            Text(name)
                .font(.headline)

            Spacer(minLength: 12)

            if case let .failed(appError) = status {
                HelpButton(
                    accessibilityLabel: "\(name) error details",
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
                }
            }

            Toggle("Enable \(name)", isOn: .constant(isEnabled))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .allowsHitTesting(false)
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private var statusIndicator: some View {
        switch status {
        case .ready:
            statusImage(
                "checkmark.circle.fill",
                title: "Ready",
                tint: .green
            )
        case .failed:
            statusImage(
                "exclamationmark.circle.fill",
                title: "Error",
                tint: .red
            )
        case .loading:
            ProgressView()
                .controlSize(.small)
                .frame(width: 16, height: 16)
                .help("Loading")
                .accessibilityLabel("Loading")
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
