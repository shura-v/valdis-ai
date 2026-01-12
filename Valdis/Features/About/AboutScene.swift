#if os(macOS)
import AppKit
import Foundation
import SwiftUI

struct AboutCommands: Commands {
    let appName: String

    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .appInfo) {
            Button("About \(appName)") {
                openWindow(id: "about")
            }
            Divider()
        }
    }
}

struct AboutScene: Scene {
    let appName: String

    var body: some Scene {
        Window("About \(appName)", id: "about") {
            AboutView(appName: appName)
        }
        .windowResizability(.contentSize)
    }
}

private struct AboutView: View {
    @Environment(\.openURL) private var openURL

    let appName: String

    private var info: AboutInfo {
        AboutInfo.make(appName: appName)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(appName)
                    .font(.largeTitle.weight(.semibold))
                HStack(spacing: 8) {
                    Text("Version \(info.version) · Build \(info.build)")
                        .font(.headline)
                    Button {
                        copyVersionAndBuild(info: info)
                    } label: {
                        Image(systemName: "doc.on.doc")
                    }
                    .buttonStyle(.borderless)
                    .help("Copy version and build")
                }
                Text(info.distributionLabel)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 12) {
                Button("Open website") {
                    openURL(info.siteURL)
                }
                .buttonStyle(.borderedProminent)
                Button("Donate") {
                    openURL(info.donateURL)
                }
            }

            Divider()

            Spacer(minLength: 0)
        }
        .padding(24)
    }

    private func copyVersionAndBuild(info: AboutInfo) {
        let text = "Version \(info.version) (Build \(info.build)) — \(info.distributionLabel)"
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }
}

private struct AboutInfo {
    let appName: String
    let version: String
    let build: String
    let distributionLabel: String
    let siteURL: URL
    let donateURL: URL

    static func make(appName: String) -> AboutInfo {
        let bundle = Bundle.main
        let version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
            ?? "Unknown"
        let build = bundle.object(forInfoDictionaryKey: kCFBundleVersionKey as String) as? String
            ?? "Unknown"

        let siteURLString = AppEnvironment.shared.siteURL
        let siteURL = URL(string: siteURLString) ?? URL(string: "https://valdis.app")!
        let donateURL = URL(string: "\(siteURLString)/donate") ?? siteURL.appendingPathComponent("donate")

        let distribution = AppDistribution.resolve(from: bundle)

        return AboutInfo(
            appName: appName,
            version: version,
            build: build,
            distributionLabel: distribution.label,
            siteURL: siteURL,
            donateURL: donateURL
        )
    }
}

private enum AppDistribution {
    case macAppStore
    case sandbox
    case direct

    var label: String {
        switch self {
        case .macAppStore:
            return "Mac App Store build"
        case .sandbox:
            return "Sandbox receipt (TestFlight or dev build)"
        case .direct:
            return "Direct download build"
        }
    }

    static func resolve(from bundle: Bundle) -> AppDistribution {
        guard let receiptURL = bundle.appStoreReceiptURL else { return .direct }
        let path = receiptURL.path
        if path.contains("sandboxReceipt") {
            return .sandbox
        }
        if path.contains("_MASReceipt") {
            return .macAppStore
        }
        return .direct
    }
}
#endif
