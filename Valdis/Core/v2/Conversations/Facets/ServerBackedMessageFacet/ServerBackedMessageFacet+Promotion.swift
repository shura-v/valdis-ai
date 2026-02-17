import Foundation
import Logging

extension ServerBackedMessageFacet {
    internal func handleMessageCreated(_ event: ConversationItemAddedEvent) async {
        await promoteMessage(
            payload: MessagePayload(
                id: event.messageID,
                conversationId: event.conversationID,
                seq: event.seq,
                isDeleted: event.isDeleted,
                role: event.role,
                kind: event.kind,
                text: event.text,
                attachmentIDs: event.message.attachment_ids,
                createdAt: event.createdAt,
                updatedAt: event.updatedAt
            ),
            source: "message_created_event"
        )
    }

    internal func handleMessageUpdated(_ event: ConversationItemUpdatedEvent) async {
        let message = event.message
        await promoteMessage(
            payload: MessagePayload(
                id: message.id,
                conversationId: event.conversation_id,
                seq: message.seq,
                isDeleted: message.is_deleted,
                role: message.role,
                kind: message.kind,
                text: message.text,
                attachmentIDs: message.attachment_ids,
                createdAt: message.created_at,
                updatedAt: message.updated_at
            ),
            source: "message_updated_event"
        )
    }

    internal func promoteMessage(
        payload: MessagePayload,
        source: String
    ) async {
        logger.info(
            "Promoting temp message",
            metadata: [
                "conversationId": .string(payload.conversationId.uuidString),
                "messageId": .string(payload.id.uuidString),
                "role": .string(payload.role.rawValue),
                "kind": .string(payload.kind.rawValue),
                "seq": .stringConvertible(payload.seq),
                "source": .string(source)
            ]
        )

        var origin: MessageOrigin = .text
        if payload.role == .user,
           let pending = try? await tempHistory.pendingMessages(payload.conversationId),
           let match = pending.first(where: { $0.id == payload.id }) {
            origin = match.origin
        }

        let tempMessage = TempMessageSnapshot(
            id: payload.id,
            conversationId: payload.conversationId,
            role: payload.role,
            origin: origin,
            text: payload.text,
            createdAt: payload.createdAt,
            updatedAt: payload.updatedAt,
            isAcknowledged: true,
            attachmentIDs: payload.attachmentIDs
        )

        let durableMessage = MessageSnapshot(
            id: payload.id,
            conversationId: payload.conversationId,
            seq: payload.seq,
            isDeleted: payload.isDeleted,
            role: payload.role,
            kind: payload.kind,
            origin: origin,
            text: payload.text,
            createdAt: payload.createdAt,
            updatedAt: payload.updatedAt,
            attachmentIDs: payload.attachmentIDs
        )

        do {
            try await tempHistory.createMessage(tempMessage)
        } catch {
            logger.debug(
                "Temp message already exists",
                metadata: [
                    "conversationId": .string(payload.conversationId.uuidString),
                    "messageId": .string(payload.id.uuidString)
                ]
            )
        }

        do {
            let result = try await tempHistory.promoteMessage(tempMessage, durableMessage)
            logger.info(
                "Temp message promotion completed",
                metadata: [
                    "conversationId": .string(payload.conversationId.uuidString),
                    "messageId": .string(payload.id.uuidString),
                    "seq": .stringConvertible(durableMessage.seq),
                    "cursorTimestamp": .string("\(result.cursor.lastSyncTimestamp.timeIntervalSince1970)"),
                    "didAdvanceCursor": boolMetadata(result.didAdvanceCursor)
                ]
            )
        } catch {
            logger.error(
                "Failed to promote temp message",
                metadata: [
                    "conversationId": .string(payload.conversationId.uuidString),
                    "messageId": .string(payload.id.uuidString),
                    "error": .string(String(describing: error))
                ]
            )
        }

        do {
            try await conversations.markActivity(payload.conversationId, payload.updatedAt)
        } catch {
            logger.error(
                "Failed to mark activity",
                metadata: [
                    "conversationId": .string(payload.conversationId.uuidString),
                    "error": .string(String(describing: error))
                ]
            )
        }

        if let snapshot = try? await conversations.snapshot(payload.conversationId) {
            await emitStateChange(snapshot: snapshot, source: source)
        }
    }

    internal func handleConversationCreated(_ event: ConversationCreatedEvent) async {
        if let dto = event.conversation {
            await importConversation(dto)
        } else {
            let now = dateProvider.now()
            let snapshot = ConversationSnapshot(
                id: event.conversationID,
                title: nil,
                createdAt: now,
                lastActivityAt: now,
                state: .idle,
                isDeleted: false
            )
            do {
                try await conversations.upsert(snapshot.toModel())
            } catch {
                logger.error(
                    "Failed to upsert created conversation",
                    metadata: [
                        "conversationId": .string(event.conversationID.uuidString),
                        "error": .string(String(describing: error))
                    ]
                )
                return
            }
            await emitStateChange(snapshot: snapshot, source: "conversation_created_event")
        }
    }

    internal func handleConversationUpdated(_ event: ConversationUpdatedEvent) async {
        logger.info(
            "Promoting conversation after conversation.updated",
            metadata: [
                "conversationId": .string(event.conversation_id.uuidString),
                "state": conversationStateMetadata(event.conversation.state)
            ]
        )
        await importConversation(event.conversation)
        let snapshot = ConversationSnapshot(
            id: event.conversation.id,
            title: event.conversation.title,
            createdAt: event.conversation.created_at,
            lastActivityAt: event.conversation.last_activity_at,
            state: event.conversation.state,
            isDeleted: event.conversation.is_deleted
        )
        await emitStateChange(snapshot: snapshot, source: "conversation_updated_event")
    }

    internal func handleConversationDeleted(_ event: ConversationDeletedEvent) async {
        do {
            _ = try await conversations.delete(event.conversationID)
        } catch {
            logger.warning(
                "Failed to delete durable conversation",
                metadata: [
                    "conversationId": .string(event.conversationID.uuidString),
                    "error": .string(String(describing: error))
                ]
            )
        }
        do {
            try await tempHistory.deleteConversation(event.conversationID)
        } catch {
            logger.warning(
                "Failed to delete temp conversation history",
                metadata: [
                    "conversationId": .string(event.conversationID.uuidString),
                    "error": .string(String(describing: error))
                ]
            )
        }
    }

    internal func importConversation(_ dto: ConversationDTO) async {
        do {
            try await conversations.importConversation(dto)
        } catch {
            logger.error(
                "Failed to import conversation",
                metadata: [
                    "conversationId": .string(dto.id.uuidString),
                    "error": .string(String(describing: error))
                ]
            )
        }
    }

    internal func emitStateChange(snapshot: ConversationSnapshot, source: String) async {
        logger.debug(
            "Emitting local conversation.updated",
            metadata: [
                "conversationId": .string(snapshot.id.uuidString),
                "source": .string(source),
                "state": conversationStateMetadata(snapshot.state)
            ]
        )
        await eventEmitter.sendConversationStateChanged(ConversationDTO(snapshot: snapshot))
    }
}
