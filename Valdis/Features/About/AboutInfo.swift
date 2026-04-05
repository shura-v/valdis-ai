//
//  AboutInfo.swift
//  Valdis
//
//  Created by super on 17.01.2026.
//
import Foundation
import StoreKit
import SwiftUI


struct AboutInfo {
    let appName: String
    let version: String
    let build: String
    let distributionLabel: String
    let systemLabel: String

    @MainActor
    static func make(appName: String) async -> AboutInfo {
        let bundle = Bundle.main
        let version =
            bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
            ?? "Unknown"
        let build =
            bundle.object(forInfoDictionaryKey: kCFBundleVersionKey as String) as? String
            ?? "Unknown"

        let distribution = await AppDistribution.resolve()
        let systemLabel = makeSystemLabel()

        return AboutInfo(
            appName: appName,
            version: version,
            build: build,
            distributionLabel: distribution.label,
            systemLabel: systemLabel
        )
    }

    static func placeholder(appName: String) -> AboutInfo {
        return AboutInfo(
            appName: appName,
            version: "Loading",
            build: "Loading",
            distributionLabel: "Loading",
            systemLabel: "Loading"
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

enum AppDistribution {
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
                return await resolveStoreKitDistribution(
                    production: .appStore,
                    fallback: .direct
                )
            #endif
        #endif
    }

    @MainActor
    static func isProductionAppStoreBuild() async -> Bool {
        switch await resolve() {
        case .appStore, .macAppStore:
            return true
        case .sandbox, .direct, .development:
            return false
        }
    }

    #if os(macOS)
        @MainActor
        private static func resolveMacDistribution() async -> AppDistribution {
            await resolveStoreKitDistribution(
                production: .macAppStore,
                fallback: .direct
            )
        }
    #endif

    @MainActor
    private static func resolveStoreKitDistribution(
        production: AppDistribution,
        fallback: AppDistribution
    ) async -> AppDistribution {
        guard let result = try? await AppTransaction.shared else {
            return fallback
        }
        switch result {
        case let .verified(transaction):
            switch transaction.environment {
            case .sandbox, .xcode:
                return .sandbox
            case .production:
                return production
            default:
                return fallback
            }
        case .unverified:
            return fallback
        }
    }
}
