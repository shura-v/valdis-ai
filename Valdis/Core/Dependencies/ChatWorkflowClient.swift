//
//  ChatWorkflowClient.swift
//  Valdis
//
//  Created by ChatGPT on 2025-11-21.
//

import ComposableArchitecture
import Foundation
import XCTestDynamicOverlay

struct ChatWorkflowProviderSession: Sendable {
    var transport: InferenceWorkflowTransport
    var requiresConnection: Bool
    var submit: @Sendable (_ event: ProviderResponseCreateEvent) async -> Void

    init(
        transport: InferenceWorkflowTransport,
        requiresConnection: Bool,
        submit: @escaping @Sendable (_ event: ProviderResponseCreateEvent) async -> Void
    ) {
        self.transport = transport
        self.requiresConnection = requiresConnection
        self.submit = submit
    }
}

struct ChatWorkflowProviderSessions: Sendable {
    var session: @Sendable (_ transport: InferenceWorkflowTransport) async -> ChatWorkflowProviderSession
    var preferred: @Sendable () async -> ChatWorkflowProviderSession

    init(
        session: @escaping @Sendable (_ transport: InferenceWorkflowTransport) async -> ChatWorkflowProviderSession,
        preferred: @escaping @Sendable () async -> ChatWorkflowProviderSession
    ) {
        self.session = session
        self.preferred = preferred
    }
}

struct ChatWorkflowClient: Sendable {
    var submit: @Sendable (_ event: ProviderResponseCreateEvent) async -> Void
    var requiresConnection: @Sendable () async -> Bool
    var providerSessions: @Sendable () -> ChatWorkflowProviderSessions
}

extension ChatWorkflowClient {
    static let unimplemented = Self(
        submit: { _ in
            XCTFail("ChatWorkflowClient.submit is unimplemented")
        },
        requiresConnection: {
            XCTFail("ChatWorkflowClient.requiresConnection is unimplemented")
            return false
        },
        providerSessions: {
            XCTFail("ChatWorkflowClient.providerSessions is unimplemented")
            return ChatWorkflowProviderSessions(
                session: { _ in
                    XCTFail("ChatWorkflowProviderSessions.session is unimplemented")
                    return ChatWorkflowProviderSession(
                        transport: .realtime,
                        requiresConnection: true,
                        submit: { _ in XCTFail("ChatWorkflowProviderSession.submit is unimplemented") }
                    )
                },
                preferred: {
                    XCTFail("ChatWorkflowProviderSessions.preferred is unimplemented")
                    return ChatWorkflowProviderSession(
                        transport: .realtime,
                        requiresConnection: true,
                        submit: { _ in XCTFail("ChatWorkflowProviderSession.submit is unimplemented") }
                    )
                }
            )
        }
    )
}

extension ChatWorkflowClient {
    static let testValue = Self(
        submit: { _ in },
        requiresConnection: { false },
        providerSessions: {
            ChatWorkflowProviderSessions(
                session: { transport in
                    ChatWorkflowProviderSession(
                        transport: transport,
                        requiresConnection: false,
                        submit: { _ in }
                    )
                },
                preferred: {
                    ChatWorkflowProviderSession(
                        transport: .realtime,
                        requiresConnection: false,
                        submit: { _ in }
                    )
                }
            )
        }
    )
}

extension ChatWorkflowClient {
    static func live(manager: InferenceWorkflowManaging) -> Self {
        Self(
            submit: { event in await manager.submit(event: event) },
            requiresConnection: { await manager.requiresConnection() },
            providerSessions: {
                ChatWorkflowProviderSessions(
                    session: { transport in
                        await manager.session(for: transport)
                    },
                    preferred: {
                        let transport = await manager.preferredTransport()
                        return await manager.session(for: transport)
                    }
                )
            }
        )
    }
}

private enum ChatWorkflowClientKey: DependencyKey {
    static let liveValue = ChatWorkflowClient.unimplemented
    static let testValue = ChatWorkflowClient.testValue
}

extension DependencyValues {
    var chatWorkflow: ChatWorkflowClient {
        get { self[ChatWorkflowClientKey.self] }
        set { self[ChatWorkflowClientKey.self] = newValue }
    }
}
