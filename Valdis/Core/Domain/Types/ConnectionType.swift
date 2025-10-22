//
//  ConnectionType.swift
//  Valdis
//
//  Created by ChatGPT on 2025-11-10.
//

public enum ConnectionType: String, Codable, Hashable, Sendable, CaseIterable {
    /// Provider executes entirely on the current device without an external service boundary.
    case onDevice
    /// Provider communicates over HTTP(S) regardless of whether the host is local or remote.
    case http
    /// Provider tunnels through another Valdis instance over WebSocket (server-backed runner).
    case serverBacked
}
