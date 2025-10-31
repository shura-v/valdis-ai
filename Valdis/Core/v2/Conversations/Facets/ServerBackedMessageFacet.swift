import Foundation
import Logging

actor ServerBackedMessageFacet {
    private let conversations: ConversationsClient
    private let tempHistory: StorageTempHistoryClient
    private let chatClient: ChatClient
    private let logger: Logger

    init(
        conversations: ConversationsClient,
        tempHistory: StorageTempHistoryClient,
        chatClient: ChatClient,
        logger: Logger = Logger(label: "Conversations.ServerBackedMessageFacet")
    ) {
        self.conversations = conversations
        self.tempHistory = tempHistory
        self.chatClient = chatClient
        self.logger = logger
    }

    func stage(_ request: ServerBackedMessageStageRequest) async throws {
        guard request.descriptor.conversationAuthority.isServerBacked else {
            throw ServerBackedMessageFacetError.unsupportedAuthority(request.descriptor.conversationAuthority)
        }

        if request.isNewConversation {
            let tempConversation = TempConversationSnapshot(
                id: request.conversationID,
                title: nil,
                createdAt: request.createdAt,
                lastActivityAt: request.createdAt,
                state: .sending
            )

            do {
                try await tempHistory.createConversation(tempConversation)
            } catch {
                logger.warning(
                    "Failed to create temp conversation",
                    metadata: [
                        "conversationId": .string(request.conversationID.uuidString),
                        "error": .string(String(describing: error))
                    ]
                )
            }

            do {
                try await conversations.createWithId(
                    request.conversationID,
                    nil,
                    request.createdAt,
                    .sending
                )
            } catch {
                try? await tempHistory.deleteConversation(request.conversationID)
                throw ServerBackedMessageFacetError.conversationCreationFailed(
                    id: request.conversationID,
                    message: String(describing: error)
                )
            }
        }

        let trimmedText = request.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmedText.isEmpty == false else {
            logger.debug(
                "Skipping stage: empty message",
                metadata: ["conversationId": .string(request.conversationID.uuidString)]
            )
            return
        }

        let tempMessage = TempMessageSnapshot(
            id: request.messageID,
            conversationId: request.conversationID,
            role: .user,
            text: trimmedText,
            createdAt: request.createdAt,
            updatedAt: request.createdAt,
            isAcknowledged: false
        )

        do {
            try await tempHistory.createMessage(tempMessage)
        } catch {
            logger.warning(
                "Failed to create temp message",
                metadata: [
                    "conversationId": .string(request.conversationID.uuidString),
                    "messageId": .string(request.messageID.uuidString),
                    "error": .string(String(describing: error))
                ]
            )
        }

        do {
            try await conversations.markActivity(
                request.conversationID,
                request.createdAt
            )
        } catch {
            logger.error(
                "Failed to mark activity",
                metadata: [
                    "conversationId": .string(request.conversationID.uuidString),
                    "error": .string(String(describing: error))
                ]
            )
        }

        do {
            try await conversations.updateState(
                request.conversationID,
                .sending
            )
        } catch {
            logger.error(
                "Failed to update conversation state to sending",
                metadata: [
                    "conversationId": .string(request.conversationID.uuidString),
                    "error": .string(String(describing: error))
                ]
            )
        }
    }

    func submit(_ request: ServerBackedMessageSubmitRequest) async throws -> ServerBackedMessageSubmitResult {
        guard request.descriptor.conversationAuthority.isServerBacked else {
            throw ServerBackedMessageFacetError.unsupportedAuthority(request.descriptor.conversationAuthority)
        }

        guard request.items.isEmpty == false else {
            return ServerBackedMessageSubmitResult(messageIDs: [])
        }

        let event = ConversationItemsCreateEvent(
            conversation_id: request.conversationID,
            items: request.items,
            model: request.model,
            params: request.params
        )

        do {
            try await chatClient.submit(event, request.descriptor)
        } catch {
            logger.error(
                "Failed to submit provider response",
                metadata: [
                    "conversationId": .string(request.conversationID.uuidString),
                    "error": .string(String(describing: error))
                ]
            )
            throw error
        }

        do {
            if let snapshot = try await conversations.snapshot(request.conversationID),
               snapshot.state == .sending {
                try await conversations.updateState(request.conversationID, .streaming)
            }
        } catch {
            logger.error(
                "Failed to update conversation state after submit",
                metadata: [
                    "conversationId": .string(request.conversationID.uuidString),
                    "error": .string(String(describing: error))
                ]
            )
        }

        return ServerBackedMessageSubmitResult(
            messageIDs: request.items.map(\.id)
        )
    }

    func handleMessageCreated(_ event: ServerBackedLLMMessageCreatedEvent) async {
        let tempMessage = TempMessageSnapshot(
            id: event.messageID,
            conversationId: event.conversationID,
            role: event.role,
            text: event.text,
            createdAt: event.createdAt,
            updatedAt: event.updatedAt,
            isAcknowledged: true
        )

        let durableMessage = MessageSnapshot(
            id: event.messageID,
            conversationId: event.conversationID,
            seq: event.seq,
            isDeleted: event.isDeleted,
            role: event.role,
            text: event.text,
            createdAt: event.createdAt,
            updatedAt: event.updatedAt
        )

        do {
            try await tempHistory.createMessage(tempMessage)
        } catch {
            logger.debug(
                "Temp message already exists",
                metadata: [
                    "conversationId": .string(event.conversationID.uuidString),
                    "messageId": .string(event.messageID.uuidString)
                ]
            )
        }

        do {
            _ = try await tempHistory.promoteMessage(tempMessage, durableMessage)
        } catch {
            logger.error(
                "Failed to promote temp message",
                metadata: [
                    "conversationId": .string(event.conversationID.uuidString),
                    "messageId": .string(event.messageID.uuidString),
                    "error": .string(String(describing: error))
                ]
            )
        }

        do {
            try await conversations.markActivity(event.conversationID, event.updatedAt)
        } catch {
            logger.error(
                "Failed to mark activity for message",
                metadata: [
                    "conversationId": .string(event.conversationID.uuidString),
                    "error": .string(String(describing: error))
                ]
            )
        }
    }
}

enum ServerBackedMessageFacetError: LocalizedError, Equatable, Sendable {
    case unsupportedAuthority(ConversationAuthority)
    case conversationCreationFailed(id: UUID, message: String)

    var errorDescription: String? {
        switch self {
        case let .unsupportedAuthority(authority):
            return "Unsupported authority: \(authority)"
        case let .conversationCreationFailed(id, message):
            return "Failed to create conversation \(id.uuidString): \(message)"
        }
    }
}
