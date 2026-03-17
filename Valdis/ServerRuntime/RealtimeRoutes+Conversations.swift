import Foundation
import Logging
import Vapor

extension RealtimeRoutes {
    internal func handleConversationListRequest(_ event: ConversationListRequestEvent, ws: WebSocket) async throws {
        do {
            let snapshots = try await storage.conversations.listOrderedByActivity()
            let dto = snapshots.map(ConversationDTO.init)
            let payloadLimit = event.payload_limit_bytes > 0
                ? event.payload_limit_bytes
                : 0
            let chunker = ConversationListChunker(payloadLimit: payloadLimit)
            let responses = try chunker.chunk(
                requestID: event.request_id,
                conversations: dto
            )
            for (index, response) in responses.enumerated() {
                var metadata: Logger.Metadata = [
                    "requestId": .string(event.request_id.uuidString),
                    "chunkIndex": .stringConvertible(index),
                    "chunkSize": .stringConvertible(response.conversations.count),
                    "hasMore": .stringConvertible(response.has_more),
                    "payloadLimitBytes": .stringConvertible(payloadLimit)
                ]
                if let payloadBytes = payloadSizeBytes(response) {
                    metadata["payloadBytes"] = .stringConvertible(payloadBytes)
                }
                try await ws.emit(
                    response,
                    logger: logger,
                    metadata: metadata
                )
            }
        } catch {
            await emitError(
                AppError(code: .storage(.conversationListFailed)),
                ws: ws,
                clientId: nil,
                requestId: event.request_id.uuidString,
                fallbackDetails: [
                    "error": String(describing: error),
                    "request_id": event.request_id.uuidString,
                    "type": RealtimeEventType.conversationListRequest.rawValue
                ]
            )
        }
    }

    internal func handleConversationRename(
        _ event: ConversationRenameRequestEvent,
        ws: WebSocket,
        clientId: UUID
    ) async throws {
        do {
            let trimmed = event.title?.trimmingCharacters(in: .whitespacesAndNewlines)
            let normalized = (trimmed?.isEmpty == true) ? nil : trimmed
            guard let _ = try await storage.conversations.snapshot(event.conversation_id) else {
                await emitError(
                    AppError(code: .realtime(.conversationNotFound)),
                    ws: ws,
                    clientId: clientId,
                    conversationId: event.conversation_id,
                    requestId: event.request_id.uuidString,
                    fallbackDetails: ["conversation_id": event.conversation_id.uuidString]
                )
                return
            }
            try await localConversationsFacet.edit(event.conversation_id, normalized)
        } catch {
            await emitError(
                AppError(code: .storage(.conversationRenameFailed)),
                ws: ws,
                clientId: clientId,
                conversationId: event.conversation_id,
                requestId: event.request_id.uuidString,
                fallbackDetails: [
                    "error": String(describing: error),
                    "conversation_id": event.conversation_id.uuidString,
                    "type": RealtimeEventType.conversationRenameRequest.rawValue
                ]
            )
        }
    }

    internal func handleConversationDelete(
        _ event: ConversationDeleteRequestEvent,
        ws: WebSocket,
        clientId: UUID
    ) async throws {
        do {
            let conversationId = event.conversation_id
            try await localConversationsFacet.delete(conversationId)
            let subscribers = await clientHub.subscribers(for: conversationId)
            if subscribers.isEmpty == false {
                for subscriber in subscribers {
                    _ = await clientHub.updateSubscription(clientId: subscriber, conversationId: nil)
                }
            }
        } catch let error as LocalConversationsFacetError {
            switch error {
            case .conversationNotFound:
                await emitError(
                    AppError(code: .realtime(.conversationNotFound)),
                    ws: ws,
                    clientId: clientId,
                    conversationId: event.conversation_id,
                    requestId: event.request_id.uuidString,
                    fallbackDetails: ["conversation_id": event.conversation_id.uuidString]
                )
            }
        } catch {
            await emitError(
                AppError(code: .storage(.conversationDeleteFailed)),
                ws: ws,
                clientId: clientId,
                conversationId: event.conversation_id,
                requestId: event.request_id.uuidString,
                fallbackDetails: [
                    "error": String(describing: error),
                    "conversation_id": event.conversation_id.uuidString,
                    "type": RealtimeEventType.conversationDeleteRequest.rawValue
                ]
            )
        }
    }

    internal func handleConversationTitleRegenerate(
        _ event: ConversationTitleRegenerateRequestEvent,
        clientId: UUID
    ) async {
        let result = await localMessageFacet.regenerateTitle(
            event.conversation_id,
            event.force
        )
        switch result {
        case .started:
            return
        case .inFlight:
            await emitTitleRegenerateFailed(
                conversationId: event.conversation_id,
                clientId: clientId,
                requestId: event.request_id.uuidString,
                appError: AppError(
                    code: .server(.titleGenerationInFlight),
                    details: AppErrorDetails([
                        "conversation_id": event.conversation_id.uuidString
                    ])
                )
            )
        case .skipped:
            await emitTitleRegenerateFailed(
                conversationId: event.conversation_id,
                clientId: clientId,
                requestId: event.request_id.uuidString,
                appError: AppError(
                    code: .server(.titleGenerationSkipped),
                    details: AppErrorDetails([
                        "conversation_id": event.conversation_id.uuidString
                    ])
                )
            )
        }
    }

    internal func emitTitleRegenerateFailed(
        conversationId: UUID,
        clientId: UUID,
        requestId: String,
        appError: AppError
    ) async {
        let payload = appError.realtimePayload(requestID: requestId)
        if let socket = await socketStore.socket(for: clientId) {
            try? await socket.emit(
                ErrorEvent(error: payload),
                logger: logger,
                metadata: [
                    "clientId": .string(clientId.uuidString),
                    "conversationId": .string(conversationId.uuidString)
                ]
            )
        }
    }

    internal func handleConversationSubscribe(_ event: ConversationSubscribeEvent, clientId: UUID, ws: WebSocket) async throws {
        _ = await clientHub.updateSubscription(clientId: clientId, conversationId: event.conversation_id)
        if let conversationId = event.conversation_id {
            let snapshots = try await storage.messages.orderedMessages(conversationId: conversationId)
            if snapshots.isEmpty == false {
                for snapshot in snapshots {
                    let event = ConversationItemAddedEvent(
                        conversation_id: conversationId,
                        message: MessageDTO(snapshot: snapshot)
                    )
                    try await ws.emit(
                        event,
                        logger: logger,
                        metadata: [
                            "conversationId": .string(conversationId.uuidString),
                            "clientId": .string(clientId.uuidString),
                            "source": .string("history_replay")
                        ]
                    )
                }
            }
        }
    }
}
