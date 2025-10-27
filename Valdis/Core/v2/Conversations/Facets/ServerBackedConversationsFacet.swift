import Foundation
import Logging

struct ServerBackedConversationsFacet: LlmConversationsFacet {
    private struct ConversationPayload: Encodable, Sendable {
        var conversationID: UUID
        var title: String?

        enum CodingKeys: String, CodingKey {
            case conversationID = "conversation_id"
            case title
        }
    }

    private let descriptor: ProviderDescriptor
    private let restConnection: any RestConnection
    private let keychain: KeychainClient
    private let uuidProvider: @Sendable () -> UUID
    private let logger: Logger

    init(
        descriptor: ProviderDescriptor,
        restConnection: any RestConnection,
        keychain: KeychainClient,
        uuidProvider: @escaping @Sendable () -> UUID,
        logger: Logger = Logger(label: "Conversations.ServerBackedFacet")
    ) {
        self.descriptor = descriptor
        self.restConnection = restConnection
        self.keychain = keychain
        self.uuidProvider = uuidProvider
        self.logger = logger
    }

    func createConversation(id: UUID, title: String?) async throws {
        try await send(
            path: "/v1/conversations",
            method: .post,
            payload: ConversationPayload(conversationID: id, title: title),
            logMessage: "Creating server conversation"
        )
    }

    func editConversation(id: UUID, title: String?) async throws {
        try await send(
            path: "/v1/conversations/\(id.uuidString)",
            method: .patch,
            payload: ConversationPayload(conversationID: id, title: title),
            logMessage: "Updating server conversation"
        )
    }

    func deleteConversation(id: UUID) async throws {
        try await send(
            path: "/v1/conversations/\(id.uuidString)",
            method: .delete,
            payload: ConversationPayload(conversationID: id, title: nil),
            logMessage: "Deleting server conversation"
        )
    }
}

private extension ServerBackedConversationsFacet {
    func send(
        path: String,
        method: RestCommand.Method,
        payload: ConversationPayload,
        logMessage: String
    ) async throws {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        let body = try encoder.encode(payload)

        var headers = try makeHeaders()
        headers["Content-Type"] = "application/json"
        headers["Accept"] = "application/json"

        let command = RestCommand(
            identifier: uuidProvider(),
            path: path,
            method: method,
            headers: headers,
            body: body
        )

        logger.debug(
            logMessage,
            metadata: [
                "conversationId": .string(payload.conversationID.uuidString),
                "providerKind": .string(descriptor.kind.rawValue)
            ]
        )

        _ = try await restConnection.execute(command)
    }

    func makeHeaders() throws -> [String: String] {
        var headers: [String: String] = [:]
        let resolved = try descriptor.authCredentials.resolved(using: keychain)
        if let header = resolved.authorizationHeader {
            headers[header.name] = header.value
        }
        return headers
    }
}
