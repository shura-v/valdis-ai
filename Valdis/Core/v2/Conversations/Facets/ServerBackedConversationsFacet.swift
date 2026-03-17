import Foundation
import Logging

struct ServerBackedConversationsFacet: LlmConversationsFacet {
    private let snapshot: ProviderSnapshot
    private let transport: any TransportConnection
    private let conversations: ConversationsClient
    private let dateProvider: @Sendable () -> Date
    private let uuidProvider: @Sendable () -> UUID
    private let logger: Logger

    init(
        snapshot: ProviderSnapshot,
        transport: any TransportConnection,
        conversations: ConversationsClient,
        dateProvider: @escaping @Sendable () -> Date = Date.init,
        uuidProvider: @escaping @Sendable () -> UUID,
        logger: Logger = Logger(label: "Conversations.ServerBackedFacet")
    ) {
        self.snapshot = snapshot
        self.transport = transport
        self.conversations = conversations
        self.dateProvider = dateProvider
        self.uuidProvider = uuidProvider
        self.logger = logger
    }

    func createConversation(id: UUID, title: String?) async throws {
        let now = dateProvider()
        try await conversations.createWithId(id, title, now, .idle)
    }

    func editConversation(id: UUID, title: String?) async throws {
        let commandID = uuidProvider()
        let event = ConversationRenameRequestEvent(
            request_id: commandID,
            conversation_id: id,
            title: title
        )
        try await Self.send(
            commandID: commandID,
            conversationID: id,
            event: event,
            snapshot: snapshot,
            transport: transport,
            logger: logger,
            logMessage: "Updating server conversation"
        )
    }

    func deleteConversation(id: UUID) async throws {
        let commandID = uuidProvider()
        let event = ConversationDeleteRequestEvent(
            request_id: commandID,
            conversation_id: id
        )
        try await Self.send(
            commandID: commandID,
            conversationID: id,
            event: event,
            snapshot: snapshot,
            transport: transport,
            logger: logger,
            logMessage: "Deleting server conversation"
        )
    }
}

private extension ServerBackedConversationsFacet {
    static func send<Event: RealtimeEvent>(
        commandID: UUID,
        conversationID: UUID,
        event: Event,
        snapshot: ProviderSnapshot,
        transport: any TransportConnection,
        logger: Logger,
        logMessage: String
    ) async throws {
        let providerKind = snapshot.kind.rawValue

        logger.debug(
            Logger.Message(stringLiteral: logMessage),
            metadata: [
                "conversationId": .string(conversationID.uuidString),
                "providerKind": .string(providerKind)
            ]
        )

        let commandKind = Swift.type(of: event).eventType.rawValue

        let envelope: RealtimeEventEnvelope
        do {
            envelope = try RealtimeEventEnvelope(event)
        } catch {
            logger.error(
                "Failed to encode conversation command",
                metadata: [
                    "conversationId": .string(conversationID.uuidString),
                    "providerKind": .string(providerKind),
                    "commandKind": .string(commandKind),
                    "error": .string(String(describing: error))
                ]
            )
            throw error
        }

        let command = TransportCommand(id: commandID, payload: .realtime(envelope))
        do {
            try await transport.send(command)
        } catch {
            logger.error(
                "Failed to dispatch conversation command",
                metadata: [
                    "conversationId": .string(conversationID.uuidString),
                    "providerKind": .string(providerKind),
                    "commandKind": .string(commandKind),
                    "error": .string(String(describing: error))
                ]
            )
            throw error
        }
    }
}
