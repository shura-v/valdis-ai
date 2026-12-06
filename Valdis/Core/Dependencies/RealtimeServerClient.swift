//
//  RealtimeServerClient.swift
//  Valdis
//
//  Created by ChatGPT on 2025-10-30.
//

import ComposableArchitecture
import Foundation
import IssueReporting

struct RealtimeServerClient: Sendable {
    var configure: @Sendable (_ configuration: RealtimeServerConfiguration) async -> RealtimeServerEvent
    var start: @Sendable (_ port: Int) async -> RealtimeServerEvent
    var stop: @Sendable () async -> RealtimeServerEvent
    var shutdown: @Sendable () async -> RealtimeServerEvent
}

extension RealtimeServerClient {
    static func live(runner: RealtimeServerRunner) -> Self {
        Self(
            configure: { configuration in
                await runOperation {
                    try await runner.configure(configuration: configuration)
                }
            },
            start: { port in
                await runOperation {
                    try await runner.start(port: port)
                }
            },
            stop: {
                await runOperation {
                    try await runner.stop()
                }
            },
            shutdown: {
                await runOperation {
                    try await runner.shutdown()
                }
            }
        )
    }

    private static func runOperation(_ operation: @Sendable () async throws -> RealtimeServerEvent) async -> RealtimeServerEvent {
        do {
            return try await operation()
        } catch let error as RealtimeServerError {
            return .failed(error)
        } catch {
            let wrapped = RealtimeServerError(error: error, attemptedPort: nil)
            return .failed(wrapped)
        }
    }
}

extension RealtimeServerClient {
    static let unimplemented = Self(
        configure: { _ in
            reportIssue("RealtimeServerClient.configure is unimplemented")
            return .failed(.init(message: "unimplemented", detail: nil, attemptedPort: nil, code: nil, domain: nil))
        },
        start: { _ in
            reportIssue("RealtimeServerClient.start is unimplemented")
            return .failed(.init(message: "unimplemented", detail: nil, attemptedPort: nil, code: nil, domain: nil))
        },
        stop: {
            reportIssue("RealtimeServerClient.stop is unimplemented")
            return .failed(.init(message: "unimplemented", detail: nil, attemptedPort: nil, code: nil, domain: nil))
        },
        shutdown: {
            reportIssue("RealtimeServerClient.shutdown is unimplemented")
            return .failed(.init(message: "unimplemented", detail: nil, attemptedPort: nil, code: nil, domain: nil))
        }
    )
}

private enum RealtimeServerClientKey: DependencyKey {
    static let liveValue = RealtimeServerClient.unimplemented
}

extension DependencyValues {
    var realtimeServerClient: RealtimeServerClient {
        get { self[RealtimeServerClientKey.self] }
        set { self[RealtimeServerClientKey.self] = newValue }
    }
}

enum RealtimeServerConfiguration: Equatable, Sendable {
    case local(port: Int)
    case disabled
}

struct RealtimeServerEndpoint: Equatable, Sendable {
    let host: String
    let port: Int
}

struct RealtimeServerError: Error, Equatable, Sendable {
    let message: String
    let detail: String?
    let attemptedPort: Int?
    let code: Int?
    let domain: String?

    init(message: String, detail: String?, attemptedPort: Int?, code: Int?, domain: String?) {
        self.message = message
        self.detail = detail
        self.attemptedPort = attemptedPort
        self.code = code
        self.domain = domain
    }

    init(error: Error, attemptedPort: Int?) {
        let nsError = error as NSError
        let detail: String?
        if let localized = (error as? LocalizedError)?.errorDescription, localized != nsError.localizedDescription {
            detail = localized
        } else {
            detail = nil
        }

        self.init(
            message: nsError.localizedDescription,
            detail: detail,
            attemptedPort: attemptedPort,
            code: nsError.code,
            domain: nsError.domain
        )
    }
}

enum RealtimeServerEvent: Equatable, Sendable {
    case configured(RealtimeServerConfiguration)
    case started(RealtimeServerEndpoint)
    case stopped
    case failed(RealtimeServerError)
}
