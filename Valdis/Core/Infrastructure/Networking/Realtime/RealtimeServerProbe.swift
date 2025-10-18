//
//  RealtimeServerProbe.swift
//  Valdis
//
//  Created by OpenAI Assistant on 2025.
//

import Foundation

enum RealtimeServerProbe {
    enum ProbeError: Swift.Error, LocalizedError {
        case invalidEndpoint

        var errorDescription: String? {
            switch self {
            case .invalidEndpoint:
                return "Realtime server endpoint is not configured."
            }
        }
    }

    static func makeRealtimeURL(host raw: String, port: Int, apiPath: String = "/api/v1/realtime") -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let parseTarget = trimmed.contains("://") ? trimmed : ("placeholder://" + trimmed)
        guard let parsed = URLComponents(string: parseTarget) else { return nil }

        let host = parsed.host ?? trimmed
        guard !host.isEmpty else { return nil }

        let path = parsed.path
        let embeddedPort = parsed.port

        let local = isLocalHost(host)
        let finalScheme = local ? "ws" : "wss"
        let finalPort = embeddedPort ?? port

        var comps = URLComponents()
        comps.scheme = finalScheme
        comps.host = host
        comps.port = finalPort
        comps.path = joinedPath(path, apiPath)

        return comps.url
    }

    static func ping(url: URL, timeout: TimeInterval = 5) async throws {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout
        let session = URLSession(configuration: configuration)
        let task = session.webSocketTask(with: url)
        task.resume()
        defer { task.cancel(with: .goingAway, reason: nil) }

        try await sendPingAsync(task: task)
    }

    private static func sendPingAsync(task: URLSessionWebSocketTask) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            task.sendPing { error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume()
                }
            }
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

    private static func isLocalHost(_ host: String) -> Bool {
        switch host {
        case "localhost", "127.0.0.1", "0.0.0.0":
            return true
        default:
            return false
        }
    }
}
