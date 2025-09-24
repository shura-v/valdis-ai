//
//  AppSettings.swift
//  Valdis
//
//  Swift 5.9+ / iOS 17+ / macOS 14+
//

import Foundation
import Observation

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
            var comps = URLComponents()
            comps.scheme = "ws"
            comps.host = "127.0.0.1"
            comps.port = realtimeLocalServerPort
            comps.path = "/api/v1/realtime"
            return comps.url
        }

        let base = realtimeRemoteServerHost.trimmingCharacters(in: .whitespacesAndNewlines)
        let compsIn = URLComponents(string: base)

        let hostString = compsIn?.host ?? ""
        let basePath: String = {
            if let path = compsIn?.path, !path.isEmpty, path != "/" {
                return path
            }
            return ""
        }()

        // Выбираем дефолтную схему: ws для localhost/127.0.0.1, иначе wss
        let defaultScheme =
            (hostString == "localhost" || hostString == "127.0.0.1" || hostString == "0.0.0.0") ? "ws" : "wss"

        var comps = URLComponents()
        comps.scheme =
            compsIn?.scheme.map { sch -> String? in
                switch sch.lowercased() {
                case "ws", "wss":
                    return sch.lowercased()
                case "http":
                    return "ws"
                case "https":
                    return "wss"
                default:
                    return nil
                }
            } ?? defaultScheme

        comps.host = hostString
        comps.port = realtimeRemoteServerPort
        comps.path = basePath + "/api/v1/realtime"
        comps.query = nil
        comps.fragment = nil

        return comps.url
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

        self.realtimeLocalServerPort = defaults.get(Int.self, forKey: .realtimeLocalServerPort) ?? 13434
        self.realtimeRemoteServerHost = defaults.get(String.self, forKey: .realtimeRemoteServerHost) ?? ""
        self.realtimeRemoteServerPort = defaults.get(Int.self, forKey: .realtimeRemoteServerPort) ?? 443
    }

    static func reset(defaults: DefaultsService = UserDefaultsService()) {
        defaults.remove(.isFirstLaunch)
        defaults.remove(.isInitialSetupComplete)
        defaults.remove(.isUsingLocalRealtimeServer)
        defaults.remove(.realtimeLocalServerPort)
        defaults.remove(.realtimeRemoteServerHost)
        defaults.remove(.realtimeRemoteServerPort)
    }
}
