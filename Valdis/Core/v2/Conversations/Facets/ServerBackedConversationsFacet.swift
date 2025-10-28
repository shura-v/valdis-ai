import Foundation
import Logging

struct ServerBackedConversationsFacet: LlmConversationsFacet {
    private struct ConversationPayload: Encodable, Sendable {
        var commandID: UUID
        var conversationID: UUID
        var title: String?

        enum CodingKeys: String, CodingKey {
            case commandID = "command_id"
            case conversationID = "conversation_id"
            case title
        }
    }

    private let descriptor: ProviderDescriptor
    private let transport: any TransportConnection
    private let uuidProvider: @Sendable () -> UUID
    private let logger: Logger

    init(
        descriptor: ProviderDescriptor,
        transport: any TransportConnection,
        uuidProvider: @escaping @Sendable () -> UUID,
        logger: Logger = Logger(label: "Conversations.ServerBackedFacet")
    ) {
        self.descriptor = descriptor
        self.transport = transport
        self.uuidProvider = uuidProvider
        self.logger = logger
    }

    func createConversation(id: UUID, title: String?) async throws {
        try await send(
            kind: "conversation.create",
            payload: ConversationPayload(commandID: uuidProvider(), conversationID: id, title: title),
            logMessage: "Creating server conversation"
        )
    }

    func editConversation(id: UUID, title: String?) async throws {
        try await send(
            kind: "conversation.rename.request",
            payload: ConversationPayload(commandID: uuidProvider(), conversationID: id, title: title),
            logMessage: "Updating server conversation"
        )
    }

    func deleteConversation(id: UUID) async throws {
        try await send(
            kind: "conversation.delete.request",
            payload: ConversationPayload(commandID: uuidProvider(), conversationID: id, title: nil),
            logMessage: "Deleting server conversation"
        )
    }

    func recomputeActiveQueues() async {
        logger.debug(
            "Requesting active queue recompute",
            metadata: ["providerKind": .string(descriptor.kind.rawValue)]
        )
    }
}

private extension ServerBackedConversationsFacet {
    private func send(
        kind: String,
        payload: ConversationPayload,
        logMessage: String
    ) async throws {
        logger.debug(
            Logger.Message(stringLiteral: logMessage),
            metadata: [
                "conversationId": .string(payload.conversationID.uuidString),
                "providerKind": .string(descriptor.kind.rawValue)
            ]
        )

        let encoder = ServerBackedJSON.makeEncoder()
        let payloadData = try encoder.encode(payload)
        let event = ServerBackedEvent.unknown(
            ServerBackedUnknownEvent(kind: kind, payload: payloadData)
        )
        let command = TransportCommand(id: payload.commandID, payload: .envelope(event))
        do {
            try await transport.send(command)
        } catch {
            logger.error(
                "Failed to dispatch conversation command",
                metadata: [
                    "conversationId": .string(payload.conversationID.uuidString),
                    "commandKind": .string(kind),
                    "error": .string(String(describing: error))
                ]
            )
            throw error
        }
    }
}
