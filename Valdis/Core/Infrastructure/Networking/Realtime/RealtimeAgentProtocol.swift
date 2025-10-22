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

    func events() -> AsyncStream<any RealtimeEvent>
    func opened() -> AsyncStream<Void>
    func closed() -> AsyncStream<Void>

    func connect(url: URL)
    func disconnect()
    func send(event: any RealtimeEvent)

    func waitUntilConnected(timeout seconds: Double) async -> Bool

    func emitWithAck(
        request: any RealtimeEvent,
        timeout seconds: Double,
        match: @escaping @Sendable (any RealtimeEvent) -> Bool,
        mapError: @escaping @Sendable (any RealtimeEvent) -> Error?
    ) async throws -> any RealtimeEvent
}

/// No-op implementation that always remains disconnected. Useful for tests or
/// scenarios where realtime transport is unavailable.
@MainActor
final class RealtimeAgentStub: NSObject, RealtimeAgentProtocol {
    @Published private(set) var connectionState: RealtimeAgentConnectionState = .disconnected

    func events() -> AsyncStream<any RealtimeEvent> {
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

    func send(event: any RealtimeEvent) {}

    func waitUntilConnected(timeout seconds: Double = 5) async -> Bool { false }

    func emitWithAck(
        request: any RealtimeEvent,
        timeout seconds: Double = 5,
        match: @Sendable (any RealtimeEvent) -> Bool,
        mapError: @Sendable (any RealtimeEvent) -> Error?
    ) async throws -> any RealtimeEvent {
        request
    }
}
