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
        capabilitySessions: CapabilitySessionsClient
    ) -> Self {
        Self(
            rename: { id, title in
                try await performWithLease(capabilitySessions: capabilitySessions) { lease in
                    guard let facet = await lease.session.currentConversationsFacet() else { return }
                    try await facet.editConversation(id: id, title: title)
                }
            },
            delete: { id in
                try await performWithLease(capabilitySessions: capabilitySessions) { lease in
                    guard let facet = await lease.session.currentConversationsFacet() else { return }
                    try await facet.deleteConversation(id: id)
                }
            },
            requestList: { requestId in
                try await performWithLease(capabilitySessions: capabilitySessions) { lease in
                    guard let transport = await lease.session.transportConnection() else { return }
                    let envelope = try RealtimeEventEnvelope(
                        ConversationListRequestEvent(request_id: requestId)
                    )
                    let command = TransportCommand(id: requestId, payload: .realtime(envelope))
                    try await transport.send(command)
                }
            }
        )
    }

    private static func performWithLease(
        capabilitySessions: CapabilitySessionsClient,
        _ operation: @escaping @Sendable (SessionLease<LlmSession>) async throws -> Void
    ) async throws {
        try await capabilitySessions.withLlmLease(nil) { lease in
            try await operation(lease)
        }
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
