//
//  ServerBackedEndpoint.swift
//  Valdis
//
//

import Foundation

struct ServerBackedEndpoint: Equatable {
    let baseURL: URL
    let host: String
    let port: Int?
    let path: String

    init?(rawValue: String) {
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.isEmpty == false else { return nil }
        guard
            let url = URL(string: trimmed),
            let scheme = url.scheme,
            Self.isSupportedScheme(scheme)
        else { return nil }

        self.init(url: url)
    }

    init?(hostInput: String, port: Int?) {
        let sanitized = Self.sanitizeHostInput(hostInput)
        guard sanitized.isEmpty == false else { return nil }

        var target = sanitized
        if let port, sanitized.contains(":") == false, sanitized.contains("/") == false {
            target += ":\(port)"
        }

        let scheme = Self.preferredScheme(for: target)
        guard let url = URL(string: "\(scheme)://\(target)") else { return nil }
        self.init(url: url)
    }

    private init?(url: URL) {
        guard
            let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
            let host = components.host,
            host.isEmpty == false
        else { return nil }

        var normalizedPath = components.path
        if normalizedPath == "/" {
            normalizedPath = ""
        }

        self.baseURL = components.url ?? url
        self.host = host
        self.port = components.port
        self.path = normalizedPath
    }

    var displayHost: String {
        var value = host
        if let port {
            value += ":\(port)"
        }
        if path.isEmpty == false {
            if path.hasPrefix("/") {
                value += path
            } else {
                value += "/" + path
            }
        }
        return value
    }

    var hasExplicitPort: Bool { port != nil }
    var hasCustomPath: Bool { path.isEmpty == false }
    var requiresPortField: Bool { !hasExplicitPort && !hasCustomPath }

    static func sanitizeHostInput(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.isEmpty == false else { return "" }

        let prefixes = ["https://", "http://", "wss://", "ws://"]
        let lowercased = trimmed.lowercased()
        for prefix in prefixes {
            if lowercased.hasPrefix(prefix) {
                let index = trimmed.index(trimmed.startIndex, offsetBy: prefix.count)
                return String(trimmed[index...])
            }
        }

        if trimmed.hasPrefix("//") {
            return String(trimmed.dropFirst(2))
        }

        return trimmed
    }

    func appendingRealtimePath(_ pathComponent: String) -> URL? {
        guard var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else { return nil }
        components.path = ServerBackedEndpoint.joinedPath(path, pathComponent)
        return components.url
    }

    private static func isSupportedScheme(_ scheme: String) -> Bool {
        switch scheme.lowercased() {
        case "wss", "ws":
            return true
        default:
            return false
        }
    }

    private static func joinedPath(_ lhs: String, _ rhs: String) -> String {
        if lhs.isEmpty { return rhs }
        if rhs.isEmpty { return lhs }
        let lhsEndsWithSlash = lhs.hasSuffix("/")
        let rhsStartsWithSlash = rhs.hasPrefix("/")
        if lhsEndsWithSlash && rhsStartsWithSlash { return lhs + rhs.dropFirst() }
        if !lhsEndsWithSlash && !rhsStartsWithSlash { return lhs + "/" + rhs }
        return lhs + rhs
    }

    private static func preferredScheme(for target: String) -> String {
        guard
            let components = URLComponents(string: "wss://\(target)"),
            let host = components.host?.lowercased()
        else {
            return "wss"
        }
        if host == "localhost" || host == "127.0.0.1" {
            return "ws"
        }
        return "wss"
    }
}
