//
//  AppSettings.swift
//  Valdis
//
//  Swift 5.9+ / iOS 17+ / macOS 14+
//

import Foundation
import Observation
import os

/// Абстракция настроек приложения для DI/моков
@MainActor
protocol AppSettingsType: AnyObject {
    var isFirstLaunch: Bool { get set }
    var isInitialSetupComplete: Bool { get set }

    var isUsingLocalRealtimeServer: Bool { get set }
    var realtimeRemoteServerHost: String { get set }
    var realtimeRemoteServerPort: Int { get set }
    var realtimeLocalServerPort: Int { get set }
    var realtimeWebSocketURL: URL? { get }
}

@MainActor
@Observable
final class AppSettings: AppSettingsType {
    @ObservationIgnored private let defaults: DefaultsService
    static let shared = AppSettings(defaults: UserDefaultsService())
    private static let log = Logger(subsystem: "Valdis", category: "AppSettings")

    var isFirstLaunch: Bool { didSet { defaults.set(isFirstLaunch, forKey: .isFirstLaunch) } }
    var isInitialSetupComplete: Bool {
        didSet { defaults.set(isInitialSetupComplete, forKey: .isInitialSetupComplete) }
    }
    var isUsingLocalRealtimeServer: Bool { didSet { defaults.set(isUsingLocalRealtimeServer, forKey: .isUsingLocalRealtimeServer) } }
    var realtimeLocalServerPort: Int { didSet { defaults.set(realtimeLocalServerPort, forKey: .realtimeLocalServerPort) } }
    var realtimeRemoteServerHost: String { didSet { defaults.set(realtimeRemoteServerHost, forKey: .realtimeRemoteServerHost) } }
    var realtimeRemoteServerPort: Int { didSet { defaults.set(realtimeRemoteServerPort, forKey: .realtimeRemoteServerPort) } }

    var realtimeWebSocketURL: URL? {
        if isUsingLocalRealtimeServer {
            return makeRealtimeWebSocketURL(
                base: "127.0.0.1",
                port: realtimeLocalServerPort,
                apiPath: "/api/v1/realtime"
            )
        }
        return makeRealtimeWebSocketURL(
            base: realtimeRemoteServerHost,
            port: realtimeRemoteServerPort,
            apiPath: "/api/v1/realtime"
        )
    }

    init(defaults: DefaultsService) {
        self.defaults = defaults

        self.isFirstLaunch = defaults.get(Bool.self, forKey: .isFirstLaunch) ?? true
        self.isInitialSetupComplete = defaults.get(Bool.self, forKey: .isInitialSetupComplete) ?? false

        #if os(macOS)
            self.isUsingLocalRealtimeServer = true
        #else
            self.isUsingLocalRealtimeServer = false
        #endif

        self.realtimeLocalServerPort = defaults.get(Int.self, forKey: .realtimeLocalServerPort)
            ?? ProviderDefaults.Transport.Realtime.defaultPort
        self.realtimeRemoteServerHost = defaults.get(String.self, forKey: .realtimeRemoteServerHost) ?? ""
        self.realtimeRemoteServerPort = defaults.get(Int.self, forKey: .realtimeRemoteServerPort)
            ?? ProviderDefaults.Transport.Realtime.defaultPort
    }

    private func makeRealtimeWebSocketURL(base: String, port: Int?, apiPath: String) -> URL? {
        let raw = base.trimmingCharacters(in: .whitespacesAndNewlines)
        AppSettings.log.debug("WS build START raw=\(raw, privacy: .public) portArg=\(String(describing: port), privacy: .public)")
        guard !raw.isEmpty else {
            AppSettings.log.error("WS build FAIL: empty base")
            return nil
        }

        // Parse once: if there's no scheme, prefix a placeholder to let URLComponents split host/port/path
        let parseTarget = raw.contains("://") ? raw : ("placeholder://" + raw)
        guard let parsed = URLComponents(string: parseTarget) else {
            AppSettings.log.error("WS build FAIL: cannot parse base=\(raw, privacy: .public)")
            return nil
        }

        let host = parsed.host ?? raw
        let path = parsed.path
        let embeddedPort = parsed.port

        guard !host.isEmpty else {
            AppSettings.log.error("WS build FAIL: missing host for base=\(raw, privacy: .public)")
            return nil
        }

        let local = isLocalHost(host)
        let finalScheme = local ? "ws" : "wss"
        let finalPort = (port ?? embeddedPort) ?? (local ? 80 : 443)

        var comps = URLComponents()
        comps.scheme = finalScheme
        comps.host = host
        comps.port = finalPort
        comps.path = joinedPath(path, apiPath)
        comps.query = nil
        comps.fragment = nil

        let url = comps.url
        if let url {
            AppSettings.log.debug("WS build OK host=\(host, privacy: .public) local=\(local) scheme=\(finalScheme) port=\(finalPort) url=\(url.absoluteString, privacy: .public)")
        } else {
            AppSettings.log.error("WS build FAIL: components -> nil URL for host=\(host, privacy: .public) scheme=\(finalScheme) port=\(finalPort) path=\(comps.path, privacy: .public)")
        }
        return url
    }

    static func reset(defaults: DefaultsService = UserDefaultsService()) {
        defaults.remove(.isFirstLaunch)
        defaults.remove(.isInitialSetupComplete)
        defaults.remove(.isUsingLocalRealtimeServer)
        defaults.remove(.realtimeLocalServerPort)
        defaults.remove(.realtimeRemoteServerHost)
        defaults.remove(.realtimeRemoteServerPort)
    }

    private func joinedPath(_ lhs: String, _ rhs: String) -> String {
        if lhs.isEmpty {
            return rhs
        }
        if rhs.isEmpty {
            return lhs
        }
        let lhsEndsWithSlash = lhs.hasSuffix("/")
        let rhsStartsWithSlash = rhs.hasPrefix("/")
        if lhsEndsWithSlash && rhsStartsWithSlash {
            return lhs + rhs.dropFirst()
        }
        if !lhsEndsWithSlash && !rhsStartsWithSlash {
            return lhs + "/" + rhs
        }
        return lhs + rhs
    }

    private func isLocalHost(_ host: String) -> Bool {
        switch host {
        case "localhost", "127.0.0.1", "0.0.0.0":
            return true
        default:
            return false
        }
    }
}
