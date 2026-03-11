import Foundation
import Logging

protocol InferenceResponseLifecycleHandling: Sendable {
    func consume(
        events: AsyncStream<InferenceEvent>,
        request: InferenceRequest,
        responseId: UUID
    ) async

    func handle(
        event: InferenceEvent,
        request: InferenceRequest,
        responseId: UUID
    ) async

    func handle(
        result: LlmResponseResult,
        request: InferenceRequest,
        responseId: UUID
    ) async
}

struct InferenceResponseLifecycleHandler: InferenceResponseLifecycleHandling, Sendable {
    let conversationRepo: ConversationRepo
    let messageRepo: MessageRepo
    let eventEmitter: any RealtimeEventEmitting
    let logger: Logger
    let titleGenerator: ConversationTitleGenerator?
    let ephemeralStateStore: any InferenceResponseEphemeralStateStoring

    init(
        conversationRepo: ConversationRepo,
        messageRepo: MessageRepo,
        eventEmitter: any RealtimeEventEmitting,
        logger: Logger,
        titleGenerator: ConversationTitleGenerator?,
        ephemeralStateStore: (any InferenceResponseEphemeralStateStoring)? = nil
    ) {
        self.conversationRepo = conversationRepo
        self.messageRepo = messageRepo
        self.eventEmitter = eventEmitter
        self.logger = logger
        self.titleGenerator = titleGenerator
        self.ephemeralStateStore = ephemeralStateStore ?? InferenceResponseEphemeralStateStore()
    }

    func consume(
        events: AsyncStream<InferenceEvent>,
        request: InferenceRequest,
        responseId: UUID
    ) async {
        for await event in events {
            await handle(
                event: event,
                request: request,
                responseId: responseId
            )
        }
    }

    func handle(
        event: InferenceEvent,
        request: InferenceRequest,
        responseId: UUID
    ) async {
        guard event.conversationID == request.conversationId else { return }
        guard event.responseID == nil || event.responseID == responseId else { return }

        switch event {
        case let .textDelta(payload):
            await ephemeralStateStore.applyTextDelta(payload)

        case let .toolCall(payload):
            await ephemeralStateStore.applyToolCall(payload)

        case let .completed(message, completion):
            await handle(
                result: .completed(message: message, completion: completion),
                request: request,
                responseId: responseId
            )
            await ephemeralStateStore.clear(responseID: responseId)

        case let .failed(payload):
            await handle(
                result: .failed(payload),
                request: request,
                responseId: responseId
            )
            await ephemeralStateStore.clear(responseID: responseId)

        case let .cancelled(payload):
            await handle(
                result: .cancelled(payload),
                request: request,
                responseId: responseId
            )
            await ephemeralStateStore.clear(responseID: responseId)
        }
    }

    func handle(
        result: LlmResponseResult,
        request: InferenceRequest,
        responseId: UUID
    ) async {
        switch result {
        case let .completed(message, completion):
            guard message.conversationID == request.conversationId,
                  completion.responseID == responseId
            else {
                logger.debug(
                    "Ignoring completion for mismatched response",
                    metadata: [
                        "conversationId": .string(request.conversationId.uuidString),
                        "responseId": .string(responseId.uuidString),
                    ]
                )
                return
            }
            await handleMessageCreated(message, request: request)
            await finalizeCompletion(payload: completion, request: request)

        case let .failed(payload):
            guard payload.responseID == responseId else { return }
            await finalizeFailure(payload: payload)

        case let .cancelled(payload):
            guard payload.responseID == responseId else { return }
            await finalizeCancellation(payload: payload)
        }
    }
}

private extension InferenceResponseLifecycleHandler {
    func handleMessageCreated(
        _ message: ConversationItemAddedEvent,
        request: InferenceRequest
    ) async {
        guard message.conversationID == request.conversationId else { return }

        let snapshot = MessageSnapshot(
            id: message.messageID,
            conversationId: message.conversationID,
            seq: message.seq,
            isDeleted: message.isDeleted,
            role: message.role,
            kind: message.kind,
            text: message.text,
            createdAt: message.createdAt,
            updatedAt: message.updatedAt,
            attachmentIDs: message.message.attachment_ids
        )

        do {
            try await messageRepo.upsert(snapshot)
            try await conversationRepo.markActivity(
                conversationId: message.conversationID,
                at: message.updatedAt
            )
        } catch {
            logger.error(
                "Failed to persist assistant message",
                metadata: [
                    "conversationId": .string(message.conversationID.uuidString),
                    "messageId": .string(message.messageID.uuidString),
                    "error": .string(String(describing: error)),
                ]
            )
        }

        do {
            try await eventEmitter.sendMessageCreated(
                MessageDTO(snapshot: snapshot),
                conversationId: message.conversationID
            )
        } catch {
            logger.error(
                "Failed to emit assistant message",
                metadata: [
                    "conversationId": .string(message.conversationID.uuidString),
                    "messageId": .string(message.messageID.uuidString),
                    "error": .string(String(describing: error)),
                ]
            )
        }
    }

    func finalizeCompletion(
        payload: ConversationResponseCompletedEvent,
        request: InferenceRequest
    ) async {
        await applyConversationState(
            payload.conversationID,
            state: .idle
        )
        logger.debug(
            "Inference completion finalized",
            metadata: [
                "conversationId": .string(payload.conversationID.uuidString),
                "responseId": .string(payload.responseID.uuidString),
            ]
        )

        if let titleGenerator {
            _ = await titleGenerator.requestGeneration(
                conversationId: payload.conversationID,
                request: request
            )
        }
    }

    func finalizeFailure(payload: ConversationResponseFailedEvent) async {
        await applyConversationState(
            payload.conversationID,
            state: .error(ConversationErrorType(details: payload.error.details)),
            errorMessage: payload.error.message
        )
        await eventEmitter.sendError(
            msg: payload.error.message,
            ws: nil,
            conversationId: payload.conversationID,
            details: ["conversation_id": payload.conversationID.uuidString]
        )
        logger.error(
            "Inference failed",
            metadata: [
                "conversationId": .string(payload.conversationID.uuidString),
                "responseId": .string(payload.responseID.uuidString),
                "error": .string(payload.error.message),
            ]
        )
    }

    func finalizeCancellation(payload: ConversationResponseCancelledEvent) async {
        await applyConversationState(
            payload.conversationID,
            state: .idle
        )
        logger.debug(
            "Inference cancelled",
            metadata: [
                "conversationId": .string(payload.conversationID.uuidString),
                "responseId": .string(payload.responseID.uuidString),
            ]
        )
    }

    func applyConversationState(
        _ conversationId: UUID,
        state: ConversationState,
        errorMessage: String? = nil
    ) async {
        do {
            try await conversationRepo.updateState(
                conversationId: conversationId,
                state: state,
                lastErrorMessage: errorMessage
            )
            if let snapshot = try await conversationRepo.snapshot(conversationId) {
                await eventEmitter.sendConversationStateChanged(ConversationDTO(snapshot: snapshot))
            }
        } catch {
            logger.error(
                "Failed to apply conversation state",
                metadata: [
                    "conversationId": .string(conversationId.uuidString),
                    "error": .string(String(describing: error)),
                ]
            )
        }
    }
}
