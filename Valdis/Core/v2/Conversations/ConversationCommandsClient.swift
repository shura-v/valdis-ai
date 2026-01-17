import Dependencies
import Foundation
import XCTestDynamicOverlay

struct ConversationCommandsClient: Sendable {
    var rename: @Sendable (_ id: UUID, _ title: String?) async throws -> Void
    var delete: @Sendable (_ id: UUID) async throws -> Void
    var requestList: @Sendable (_ requestId: UUID) async throws -> Void
    var regenerateTitle: @Sendable (_ id: UUID, _ force: Bool) async throws -> ConversationTitleGenerator.RequestResult

    init(
        rename: @escaping @Sendable (_ id: UUID, _ title: String?) async throws -> Void,
        delete: @escaping @Sendable (_ id: UUID) async throws -> Void,
        requestList: @escaping @Sendable (_ requestId: UUID) async throws -> Void,
        regenerateTitle: @escaping @Sendable (_ id: UUID, _ force: Bool) async throws -> ConversationTitleGenerator.RequestResult = { _, _ in .skipped }
    ) {
        self.rename = rename
        self.delete = delete
        self.requestList = requestList
        self.regenerateTitle = regenerateTitle
    }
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
        },
        regenerateTitle: { _, _ in
            XCTFail("ConversationCommandsClient.regenerateTitle is unimplemented")
            return .skipped
        }
    )

    static let testValue = Self(
        rename: { _, _ in },
        delete: { _ in },
        requestList: { _ in },
        regenerateTitle: { _, _ in .started }
    )

    static func live(
        capabilitySessions: CapabilitySessionsClient,
        localConversationsFacet: LocalConversationsFacet,
        titleRegenerator: (@Sendable (_ id: UUID, _ force: Bool) async -> ConversationTitleGenerator.RequestResult)? = nil
    ) -> Self {
        Self(
            rename: { id, title in
                try await performWithSession(capabilitySessions: capabilitySessions) { session, state in
                    if state.conversationAuthority?.isServerBacked ?? true {
                        guard let facet = await session.currentConversationsFacet() else { return }
                        try await facet.editConversation(id: id, title: title)
                        return
                    }
                    try await localConversationsFacet.editConversation(id: id, title: title)
                }
            },
            delete: { id in
                try await performWithSession(capabilitySessions: capabilitySessions) { session, state in
                    if state.conversationAuthority?.isServerBacked ?? true {
                        if try await localConversationsFacet.deleteTempConversationIfPresent(id) {
                            return
                        }
                        guard let facet = await session.currentConversationsFacet() else { return }
                        try await facet.deleteConversation(id: id)
                        return
                    }

                    try await localConversationsFacet.deleteConversation(id: id)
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
            },
            regenerateTitle: { id, force in
                let box = ResultBox<ConversationTitleGenerator.RequestResult>()
                try await performWithSession(capabilitySessions: capabilitySessions) { session, state in
                    let resolved: ConversationTitleGenerator.RequestResult
                    if state.conversationAuthority?.isServerBacked ?? true {
                        guard let transport = await session.transportConnection() else {
                            resolved = .inFlight
                            await box.store(resolved)
                            return
                        }
                        let requestID = UUID()
                        let envelope = try RealtimeEventEnvelope(
                            ConversationTitleRegenerateRequestEvent(
                                conversation_id: id,
                                force: force
                            )
                        )
                        let command = TransportCommand(id: requestID, payload: .realtime(envelope))
                        try await transport.send(command)
                        resolved = .started
                        await box.store(resolved)
                        return
                    }

                    guard let titleRegenerator else {
                        resolved = .inFlight
                        await box.store(resolved)
                        return
                    }
                    resolved = await titleRegenerator(id, force)
                    await box.store(resolved)
                }
                return await box.value() ?? .inFlight
            }
        )
    }
}

private extension ConversationCommandsClient {
    static func performWithSession(
        capabilitySessions: CapabilitySessionsClient,
        _ operation: @escaping @Sendable (LlmSession, SessionState) async throws -> Void
    ) async throws {
        try await capabilitySessions.withLlmSession(operation)
    }
}

private actor ResultBox<Value: Sendable> {
    private var storage: Value?

    func store(_ value: Value) {
        storage = value
    }

    func value() -> Value? {
        storage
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
