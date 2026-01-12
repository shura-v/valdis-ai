import Foundation
import SwiftUI
#if os(macOS)
import AppKit
import StoreKit
#endif
#if os(iOS)
import UIKit
#endif

struct AboutView: View {
    @Environment(\.openURL) private var openURL

    let appName: String
    @State private var info: AboutInfo

    init(appName: String) {
        self.appName = appName
        _info = State(initialValue: AboutInfo.placeholder(appName: appName))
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
                    #if os(macOS)
                        .buttonStyle(.borderless)
                        .help("Copy version and build")
                    #endif
                }
                Text(info.distributionLabel)
                    .foregroundStyle(.secondary)
                Text(info.systemLabel)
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
                .buttonStyle(.bordered)
            }

            Divider()

            Spacer(minLength: 0)
        }
        .padding(24)
        .task {
            info = await AboutInfo.make(appName: appName)
        }
    }

    private func copyVersionAndBuild(info: AboutInfo) {
        let text = [
            "Version \(info.version) (Build \(info.build)) — \(info.distributionLabel)",
            info.systemLabel
        ].joined(separator: "\n")
        #if os(macOS)
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setString(text, forType: .string)
        #elseif os(iOS)
            UIPasteboard.general.string = text
        #endif
    }
}

struct AboutInfo {
    let appName: String
    let version: String
    let build: String
    let distributionLabel: String
    let systemLabel: String
    let siteURL: URL
    let donateURL: URL

    @MainActor
    static func make(appName: String) async -> AboutInfo {
        let bundle = Bundle.main
        let version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
            ?? "Unknown"
        let build = bundle.object(forInfoDictionaryKey: kCFBundleVersionKey as String) as? String
            ?? "Unknown"

        let siteURL = URL(string: AppEnvironment.shared.siteURL)!
        let donateURL = siteURL.appendingPathComponent("donate")

        let distribution = await AppDistribution.resolve()
        let systemLabel = makeSystemLabel()

        return AboutInfo(
            appName: appName,
            version: version,
            build: build,
            distributionLabel: distribution.label,
            systemLabel: systemLabel,
            siteURL: siteURL,
            donateURL: donateURL
        )
    }

    static func placeholder(appName: String) -> AboutInfo {
        let siteURL = URL(string: AppEnvironment.shared.siteURL)!
        return AboutInfo(
            appName: appName,
            version: "Loading",
            build: "Loading",
            distributionLabel: "Loading",
            systemLabel: "Loading",
            siteURL: siteURL,
            donateURL: siteURL.appendingPathComponent("donate")
        )
    }

    @MainActor
    private static func makeSystemLabel() -> String {
        let osVersion = ProcessInfo.processInfo.operatingSystemVersion
        let formatted = formattedVersion(osVersion)
        #if os(iOS)
            let device = deviceModelIdentifier()
            return "iOS \(formatted) — \(device)"
        #elseif os(macOS)
            return "macOS \(formatted)"
        #endif
    }

    private static func formattedVersion(_ version: OperatingSystemVersion) -> String {
        if version.patchVersion > 0 {
            return "\(version.majorVersion).\(version.minorVersion).\(version.patchVersion)"
        }
        return "\(version.majorVersion).\(version.minorVersion)"
    }

    #if os(iOS)
        @MainActor
        private static func deviceModelIdentifier() -> String {
            var systemInfo = utsname()
            uname(&systemInfo)
            let identifier = withUnsafePointer(to: &systemInfo.machine) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(_SYS_NAMELEN)) {
                    String(cString: $0)
                }
            }
            return identifier.isEmpty ? UIDevice.current.model : identifier
        }
    #endif
}

private enum AppDistribution {
    case appStore
    case macAppStore
    case sandbox
    case direct
    case development

    var label: String {
        switch self {
        case .appStore:
            return "App Store build"
        case .macAppStore:
            return "Mac App Store build"
        case .sandbox:
            return "Sandbox receipt (TestFlight or dev build)"
        case .direct:
            return "Direct download build"
        case .development:
            return "Development build"
        }
    }

    @MainActor
    static func resolve() async -> AppDistribution {
        #if DEBUG
            return .development
        #else
            #if os(macOS)
                return await resolveMacDistribution()
            #elseif targetEnvironment(simulator)
                return .sandbox
            #else
                let receiptFileName = Bundle.main.appStoreReceiptURL?.lastPathComponent
                if receiptFileName == "sandboxReceipt" {
                    return .sandbox
                }
                return .appStore
            #endif
        #endif
    }

    #if os(macOS)
        @MainActor
        private static func resolveMacDistribution() async -> AppDistribution {
            do {
                let transaction = try await AppTransaction.shared
                switch transaction {
                case let .verified(transaction):
                    switch transaction.environment {
                    case .production:
                        return .macAppStore
                    case .sandbox, .xcode:
                        return .sandbox
                    default:
                        return .direct
                    }
                case .unverified:
                    return .sandbox
                @unknown default:
                    return .direct
                }
            } catch {
                return .direct
            }
        }
    #endif
}

#if os(macOS)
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
#endif
