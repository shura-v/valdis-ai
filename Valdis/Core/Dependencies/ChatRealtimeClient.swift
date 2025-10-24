//
//  ChatRealtimeClient.swift
//  Valdis
//
//  Created by ChatGPT on 2025-11-21.
//

import ComposableArchitecture
import Foundation
import XCTestDynamicOverlay

struct ChatRealtimeClient: Sendable {
    var connectionState: @Sendable @MainActor () -> RealtimeAgentConnectionState
    var connect: @Sendable @MainActor (_ url: URL) -> Void
    var disconnect: @Sendable @MainActor () -> Void
    var send: @Sendable @MainActor (_ event: any RealtimeEvent) -> Void
    var events: @Sendable @MainActor () -> AsyncStream<any RealtimeEvent>
    var opened: @Sendable @MainActor () -> AsyncStream<Void>
    var closed: @Sendable @MainActor () -> AsyncStream<Void>
    var waitUntilConnected: @Sendable (_ timeout: TimeInterval) async -> Bool
    var emitWithAck: @Sendable (
        _ request: any RealtimeEvent,
        _ timeout: TimeInterval,
        _ match: @escaping @Sendable (any RealtimeEvent) -> Bool,
        _ mapError: @escaping @Sendable (any RealtimeEvent) -> Error?
    ) async throws -> any RealtimeEvent
}

extension ChatRealtimeClient {
    static let unimplemented = Self(
        connectionState: {
            XCTFail("ChatRealtimeClient.connectionState is unimplemented")
            return .disconnected
        },
        connect: { _ in XCTFail("ChatRealtimeClient.connect is unimplemented") },
        disconnect: { XCTFail("ChatRealtimeClient.disconnect is unimplemented") },
        send: { _ in XCTFail("ChatRealtimeClient.send is unimplemented") },
        events: {
            XCTFail("ChatRealtimeClient.events is unimplemented")
            return AsyncStream { $0.finish() }
        },
        opened: {
            XCTFail("ChatRealtimeClient.opened is unimplemented")
            return AsyncStream { $0.finish() }
        },
        closed: {
            XCTFail("ChatRealtimeClient.closed is unimplemented")
            return AsyncStream { $0.finish() }
        },
        waitUntilConnected: { _ in
            XCTFail("ChatRealtimeClient.waitUntilConnected is unimplemented")
            return false
        },
        emitWithAck: { _, _, _, _ in
            XCTFail("ChatRealtimeClient.emitWithAck is unimplemented")
            struct Unimplemented: Error {}
            throw Unimplemented()
        }
    )
}

extension ChatRealtimeClient {
    static let testValue = Self(
        connectionState: { .disconnected },
        connect: { _ in },
        disconnect: {},
        send: { _ in },
        events: {
            AsyncStream { continuation in
                continuation.finish()
            }
        },
        opened: {
            AsyncStream { continuation in
                continuation.finish()
            }
        },
        closed: {
            AsyncStream { continuation in
                continuation.finish()
            }
        },
        waitUntilConnected: { _ in false },
        emitWithAck: { request, _, _, _ in request }
    )
}

extension ChatRealtimeClient {
    static func live(agent: some RealtimeAgentProtocol) -> Self {
        Self(
            connectionState: { agent.connectionState },
            connect: { url in agent.connect(url: url) },
            disconnect: { agent.disconnect() },
            send: { event in agent.send(event: event) },
            events: { agent.events() },
            opened: { agent.opened() },
            closed: { agent.closed() },
            waitUntilConnected: { timeout in await agent.waitUntilConnected(timeout: timeout) },
            emitWithAck: { request, timeout, match, mapError in
                try await agent.emitWithAck(
                    request: request,
                    timeout: timeout,
                    match: match,
                    mapError: mapError
                )
            }
        )
    }
}

private enum ChatRealtimeClientKey: DependencyKey {
    static let liveValue = ChatRealtimeClient.unimplemented
    static let testValue = ChatRealtimeClient.testValue
}

extension DependencyValues {
    var chatRealtime: ChatRealtimeClient {
        get { self[ChatRealtimeClientKey.self] }
        set { self[ChatRealtimeClientKey.self] = newValue }
    }
}
