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
        await hydrateAttachmentsIfNeeded(
            conversationID: event.conversationID,
            attachmentIDs: event.message.attachment_ids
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
        await hydrateAttachmentsIfNeeded(
            conversationID: event.conversation_id,
            attachmentIDs: message.attachment_ids
        )
    }

    internal func promoteMessage(
        payload: MessagePayload,
        source: String
    ) async {
        let existingSnapshot = (try? await messages.snapshot(payload.id)) ?? nil
        let resolvedOrigin = existingSnapshot?.origin ?? .text

        logger.info(
            "Upserting durable message",
            metadata: [
                "conversationId": .string(payload.conversationId.uuidString),
                "messageId": .string(payload.id.uuidString),
                "role": .string(payload.role.rawValue),
                "kind": .string(payload.kind.rawValue),
                "seq": .stringConvertible(payload.seq),
                "source": .string(source)
            ]
        )

        let durableMessage = MessageSnapshot(
            id: payload.id,
            conversationId: payload.conversationId,
            seq: payload.seq,
            isDeleted: payload.isDeleted,
            role: payload.role,
            kind: payload.kind,
            origin: resolvedOrigin,
            text: payload.text,
            createdAt: payload.createdAt,
            updatedAt: payload.updatedAt,
            attachmentIDs: payload.attachmentIDs
        )

        do {
            try await messages.upsert(durableMessage)
            logger.info(
                "Durable message upsert completed",
                metadata: [
                    "conversationId": .string(payload.conversationId.uuidString),
                    "messageId": .string(payload.id.uuidString),
                    "seq": .stringConvertible(durableMessage.seq)
                ]
            )
        } catch {
            logger.error(
                "Failed to upsert durable message",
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
            lastErrorMessage: event.conversation.last_error_message,
            lastAppErrorCode: event.conversation.last_app_error_code.flatMap(AppErrorCode.init(stableCode:)),
            state: event.conversation.state,
            isDeleted: event.conversation.is_deleted
        )
        await emitStateChange(snapshot: snapshot, source: "conversation_updated_event")
    }

    internal func handleConversationDeleted(_ event: ConversationDeletedEvent) async {
        do {
            try await conversationDeletion.applyRemoteDeletion(event.conversationID)
        } catch {
            logger.warning(
                "Failed to delete durable conversation",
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
