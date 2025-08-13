//
//  URL+Normalize.swift
//  Valdis
//
//  Created by Alexander Vlasov on 13. 8. 2025..
//
import Foundation

public extension String {
    /// Normalizes a user-entered base URL string.
    /// - Ensures scheme (defaults to `http`).
    /// - Rewrites loopback hosts ("localhost", "::1") to IPv4 `127.0.0.1` for consistent behavior.
    /// - Collapses duplicate path slashes and removes a trailing slash for base URLs.
    /// - Fills missing host (e.g., ":11434") with `127.0.0.1`.
    func normalizedURL(defaultScheme: String = "http") -> String {
        var s = self.trimmingCharacters(in: .whitespacesAndNewlines)

        // Ensure scheme (case-insensitive)
        let lower = s.lowercased()
        let hasScheme = lower.hasPrefix("http://") || lower.hasPrefix("https://")
        if !hasScheme {
            if s.hasPrefix("//") {
                // protocol-relative: //host/path -> http://host/path
                s = defaultScheme + "://" + String(s.dropFirst(2))
            } else {
                // path-only or host without scheme: keep leading "/" if present
                s = defaultScheme + "://" + s
            }
        }

        guard var comp = URLComponents(string: s) else { return s }

        // Normalize host
        if let host = comp.host, !host.isEmpty {
            if host == "localhost" || host == "::1" || host == "[::1]" {
                comp.host = "127.0.0.1"
            }
        } else {
            // Missing host (e.g., ":11434" or "/api") → loopback IPv4
            comp.host = "127.0.0.1"
        }

        // Collapse duplicate slashes in path
        var path = comp.path
        while path.contains("//") { path = path.replacingOccurrences(of: "//", with: "/") }
        // For a *root* only, drop trailing slash; keep non-empty paths
        if path == "/" && comp.query == nil && comp.fragment == nil { path = "" }
        comp.path = path

        return comp.string ?? s
    }
}
