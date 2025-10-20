//
//  RealtimeAgentProtocol.swift
//  Valdis
//
//  Created by OpenAI Assistant on 2025-10-18.
//

import Combine
import Foundation

/// Shared connection state surface exposed by realtime transports.
enum RealtimeAgentConnectionState: Equatable {
    case disconnected
    case connecting
    case connected
}

/// Protocol describing the realtime transport surface that the rest of the
/// application depends on.
@MainActor
protocol RealtimeAgentProtocol: ObservableObject, Sendable {
    var connectionState: RealtimeAgentConnectionState { get }

    func events() -> AsyncStream<RealtimeEvent>
    func opened() -> AsyncStream<Void>
    func closed() -> AsyncStream<Void>

    func connect(url: URL)
    func disconnect()
    func send(event: RealtimeEvent)

    func waitUntilConnected(timeout seconds: Double) async -> Bool

    func emitWithAck(
        request: RealtimeEvent,
        timeout seconds: Double,
        match: @escaping (RealtimeEvent) -> Bool,
        mapError: @escaping (RealtimeEvent) -> Error?
    ) async throws -> RealtimeEvent
}

/// No-op implementation that always remains disconnected. Useful for tests or
/// scenarios where realtime transport is unavailable.
@MainActor
final class RealtimeAgentStub: ObservableObject, RealtimeAgentProtocol {
    @Published private(set) var connectionState: RealtimeAgentConnectionState = .disconnected

    func events() -> AsyncStream<RealtimeEvent> {
        AsyncStream { continuation in
            continuation.finish()
        }
    }

    func opened() -> AsyncStream<Void> {
        AsyncStream { continuation in
            continuation.finish()
        }
    }

    func closed() -> AsyncStream<Void> {
        AsyncStream { continuation in
            continuation.finish()
        }
    }

    func connect(url: URL) {}

    func disconnect() {}

    func send(event: RealtimeEvent) {}

    func waitUntilConnected(timeout seconds: Double = 5) async -> Bool { false }

    func emitWithAck(
        request: RealtimeEvent,
        timeout seconds: Double = 5,
        match: @escaping (RealtimeEvent) -> Bool,
        mapError: @escaping (RealtimeEvent) -> Error?
    ) async throws -> RealtimeEvent {
        request
    }
}

extension RealtimeAgentStub: @unchecked Sendable {}
