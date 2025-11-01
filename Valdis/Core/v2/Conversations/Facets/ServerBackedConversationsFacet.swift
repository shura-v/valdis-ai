import Foundation
import Logging

struct ServerBackedConversationsFacet: LlmConversationsFacet {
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
        logger.debug(
            "Ignoring explicit conversation.create; creation happens via conversation.items.create",
            metadata: [
                "conversationId": .string(id.uuidString),
                "providerKind": .string(descriptor.kind.rawValue)
            ]
        )
    }

    func editConversation(id: UUID, title: String?) async throws {
        let commandID = uuidProvider()
        let event = ConversationRenameRequestEvent(
            conversation_id: id,
            title: title
        )
        try await send(
            commandID: commandID,
            conversationID: id,
            event: event,
            logMessage: "Updating server conversation"
        )
    }

    func deleteConversation(id: UUID) async throws {
        let commandID = uuidProvider()
        let event = ConversationDeleteRequestEvent(conversation_id: id)
        try await send(
            commandID: commandID,
            conversationID: id,
            event: event,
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
    private func send<Event: RealtimeEvent>(
        commandID: UUID,
        conversationID: UUID,
        event: Event,
        logMessage: String
    ) async throws {
        logger.debug(
            Logger.Message(stringLiteral: logMessage),
            metadata: [
                "conversationId": .string(conversationID.uuidString),
                "providerKind": .string(descriptor.kind.rawValue)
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
                    "providerKind": .string(descriptor.kind.rawValue),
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
                    "providerKind": .string(descriptor.kind.rawValue),
                    "commandKind": .string(commandKind),
                    "error": .string(String(describing: error))
                ]
            )
            throw error
        }
    }
}
