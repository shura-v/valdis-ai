import Dependencies
import Foundation
import XCTestDynamicOverlay

struct ConversationCommandsClient: Sendable {
    var rename: @Sendable (_ id: UUID, _ title: String?) async throws -> Void
    var delete: @Sendable (_ id: UUID) async throws -> Void
    var requestList: @Sendable (_ requestId: UUID) async throws -> Void
}

extension ConversationCommandsClient {
    static let unimplemented = Self(
        rename: { _, _ in
            XCTFail("ConversationCommandsClient.rename is unimplemented")
        },
        delete: { _ in
            XCTFail("ConversationCommandsClient.delete is unimplemented")
        },
        requestList: { _ in
            XCTFail("ConversationCommandsClient.requestList is unimplemented")
        }
    )

    static let testValue = Self(
        rename: { _, _ in },
        delete: { _ in },
        requestList: { _ in }
    )

    static func live(
        capabilitySessions: CapabilitySessionsClient,
        conversations: ConversationsClient,
        messages: MessagesClient
    ) -> Self {
        Self(
            rename: { id, title in
                try await performWithSession(capabilitySessions: capabilitySessions) { session, _ in
                    guard let facet = await session.currentConversationsFacet() else { return }
                    try await facet.editConversation(id: id, title: title)
                }
            },
            delete: { id in
                try await performWithSession(capabilitySessions: capabilitySessions) { session, state in
                    if state.conversationAuthority?.isServerBacked ?? true {
                        guard let facet = await session.currentConversationsFacet() else { return }
                        try await facet.deleteConversation(id: id)
                        return
                    }

                    guard let snapshot = try await conversations.delete(id) else { return }
                    try await messages.deleteConversation(snapshot.id)
                }
            },
            requestList: { requestId in
                try await performWithSession(capabilitySessions: capabilitySessions) { session, _ in
                    guard let transport = await session.transportConnection() else { return }
                    let envelope = try RealtimeEventEnvelope(
                        ConversationListRequestEvent(request_id: requestId)
                    )
                    let command = TransportCommand(id: requestId, payload: .realtime(envelope))
                    try await transport.send(command)
                }
            }
        )
    }

    private static func performWithSession(
        capabilitySessions: CapabilitySessionsClient,
        _ operation: @escaping @Sendable (LlmSession, SessionState) async throws -> Void
    ) async throws {
        try await capabilitySessions.withLlmSession(operation)
    }
}

private enum ConversationCommandsClientKey: DependencyKey {
    static let liveValue = ConversationCommandsClient.unimplemented
    static let testValue = ConversationCommandsClient.testValue
}

extension DependencyValues {
    var conversationCommands: ConversationCommandsClient {
        get { self[ConversationCommandsClientKey.self] }
        set { self[ConversationCommandsClientKey.self] = newValue }
    }
}
