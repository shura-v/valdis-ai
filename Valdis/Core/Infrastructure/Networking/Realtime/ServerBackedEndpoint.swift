//
//  ServerBackedEndpoint.swift
//  Valdis
//
//  Created by OpenAI Assistant on 2025-10-19.
//

import Foundation

struct ServerBackedEndpoint: Equatable {
    let host: String
    let port: Int?
    let isLocal: Bool

    init?(rawValue: String) {
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.isEmpty == false else { return nil }

        let target = trimmed.contains("://") ? trimmed : "placeholder://" + trimmed
        guard let components = URLComponents(string: target) else { return nil }

        let hostComponent: String
        if let host = components.host, host.isEmpty == false {
            hostComponent = host
        } else {
            hostComponent = trimmed
        }

        let normalizedHost = hostComponent.trimmingCharacters(in: .whitespacesAndNewlines)
        guard normalizedHost.isEmpty == false else { return nil }

        self.host = normalizedHost
        self.port = components.port
        self.isLocal = ServerBackedEndpoint.isLocalHost(normalizedHost)
    }

    func resolvedPort(local: Int, remote: Int) -> Int {
        if let port { return port }
        return isLocal ? local : remote
    }

    private static func isLocalHost(_ host: String) -> Bool {
        switch host.lowercased() {
        case "localhost", "127.0.0.1", "0.0.0.0":
            return true
        default:
            return false
        }
    }
}
