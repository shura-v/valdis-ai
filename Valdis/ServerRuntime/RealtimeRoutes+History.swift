import Foundation
import Logging
import Vapor

extension RealtimeRoutes {
    internal func handleHistoryRequest(_ event: ConversationHistoryRequestEvent, ws: WebSocket) async throws {
        do {
            let snapshots = try await storage.messages.orderedMessages(conversationId: event.conversation_id)
            let dto = snapshots.map(MessageDTO.init)
            let result = ConversationHistoryResponseEvent(
                request_id: event.request_id,
                conversation_id: event.conversation_id,
                messages: dto
            )
            try await ws.emit(
                result,
                logger: logger,
                metadata: [
                    "requestId": .string(event.request_id.uuidString),
                    "conversationId": .string(event.conversation_id.uuidString)
                ]
            )
        } catch {
            let payload = RealtimeErrorPayload.from(
                appError: AppError(code: .storage(.historyLoadFailed)),
                fallbackDetails: [
                    "conversation_id": event.conversation_id.uuidString,
                    "since_seq": event.since_seq.map(String.init) ?? "nil",
                    "type": RealtimeEventType.conversationHistoryRequest.rawValue,
                    "request_id": event.request_id.uuidString
                ]
            )
            await emitError(
                payload.message,
                ws: ws,
                clientId: nil,
                conversationId: event.conversation_id,
                requestId: event.request_id.uuidString,
                details: payload.details
            )
        }
    }

    internal func handleHistorySyncRequest(_ event: HistorySyncRequestEvent, ws: WebSocket) async throws {
        let conversationId = event.conversation_id
        do {
            try await ensureConversationExists(for: event)

            var latestAppliedTimestamp: Date?
            for message in event.messages {
                let didUpdate = try await upsertIncomingHistoryMessageIfNewer(message)
                if didUpdate {
                    if let current = latestAppliedTimestamp {
                        latestAppliedTimestamp = max(current, message.updatedAt)
                    } else {
                        latestAppliedTimestamp = message.updatedAt
                    }
                }
            }

            if let latestAppliedTimestamp {
                try await storage.conversations.markActivity(
                    conversationId: conversationId,
                    at: latestAppliedTimestamp
                )
            }

            let snapshots = try await storage.messages.historySnapshots(conversationId: conversationId)
            var responseCursor = event.cursor
            var outgoing: [MessageSnapshot] = []

            for snapshot in snapshots {
                let candidate = HistorySyncCursor(
                    lastUpdatedAt: snapshot.updatedAt,
                    lastMessageID: snapshot.id
                )
                if candidate.isLexicographicallyAfter(event.cursor) {
                    outgoing.append(snapshot)
                }
                if candidate.isLexicographicallyAfter(responseCursor) {
                    responseCursor = candidate
                }
            }

            let payloadLimit = event.payload_limit_bytes > 0
                ? event.payload_limit_bytes
                : 0
            let chunker = HistorySyncResponseChunker(payloadLimit: payloadLimit)

            if outgoing.isEmpty {
                let response = HistorySyncResponseEvent(
                    request_id: event.request_id,
                    conversation_id: conversationId,
                    cursor: responseCursor,
                    messages: [],
                    has_more: false
                )
                var metadata: Logger.Metadata = [
                    "requestId": .string(event.request_id.uuidString),
                    "conversationId": .string(conversationId.uuidString),
                    "chunkIndex": .stringConvertible(0),
                    "chunkSize": .stringConvertible(0),
                    "hasMore": .stringConvertible(false),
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
            } else {
                var startIndex = outgoing.startIndex
                var chunkIndex = 0
                repeat {
                    let chunk = try chunker.chunk(
                        requestID: event.request_id,
                        conversationID: conversationId,
                        cursor: responseCursor,
                        messages: outgoing,
                        startIndex: startIndex
                    )
                    guard chunk.consumed > 0 else { break }

                    startIndex += chunk.consumed
                    let hasMore = startIndex < outgoing.count
                    responseCursor = chunk.cursor

                    let response = HistorySyncResponseEvent(
                        request_id: event.request_id,
                        conversation_id: conversationId,
                        cursor: responseCursor,
                        messages: chunk.chunk,
                        has_more: hasMore
                    )

                    var metadata: Logger.Metadata = [
                        "requestId": .string(event.request_id.uuidString),
                        "conversationId": .string(conversationId.uuidString),
                        "chunkIndex": .stringConvertible(chunkIndex),
                        "chunkSize": .stringConvertible(chunk.chunk.count),
                        "hasMore": .stringConvertible(hasMore),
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

                    chunkIndex += 1
                } while startIndex < outgoing.count
            }
        } catch {
            logger.error(
                "Failed to sync history",
                metadata: [
                    "conversationId": .string(conversationId.uuidString),
                    "requestId": .string(event.request_id.uuidString),
                    "error": .string(String(describing: error))
                ]
            )
            let payload = RealtimeErrorPayload.from(
                appError: AppError(code: .storage(.historySyncFailed)),
                fallbackDetails: [
                    "conversation_id": conversationId.uuidString,
                    "type": RealtimeEventType.historySyncRequest.rawValue,
                    "request_id": event.request_id.uuidString,
                    "error": String(describing: error)
                ]
            )
            await emitError(
                payload.message,
                ws: ws,
                clientId: nil,
                conversationId: conversationId,
                requestId: event.request_id.uuidString,
                details: payload.details
            )
        }
    }

    internal func ensureConversationExists(for event: HistorySyncRequestEvent) async throws {
        let conversationId = event.conversation_id
        let existingSnapshot = try await storage.conversations.snapshot(conversationId)

        if let snapshot = event.conversation {
            if let existingSnapshot {
                let shouldUpsert = snapshot.lastActivityAt > existingSnapshot.lastActivityAt ||
                    snapshot.title != existingSnapshot.title ||
                    snapshot.state != existingSnapshot.state ||
                    snapshot.isDeleted != existingSnapshot.isDeleted
                if shouldUpsert {
                    try await storage.conversations.upsert(snapshot)
                }
            } else {
                try await storage.conversations.upsert(snapshot)
            }
            return
        }

        guard existingSnapshot == nil else { return }

        let createdAt = event.messages.map(\MessageSnapshot.createdAt).min() ?? Date()
        let lastActivity = event.messages.map(\MessageSnapshot.updatedAt).max() ?? createdAt

        try await storage.conversations.create(
            id: conversationId,
            title: nil,
            createdAt: createdAt,
            state: .idle
        )
        try await storage.conversations.markActivity(conversationId: conversationId, at: lastActivity)
    }

    internal func upsertIncomingHistoryMessageIfNewer(_ message: MessageSnapshot) async throws -> Bool {
        if let existing = try await storage.messages.getSnapshot(message.id) {
            if existing.updatedAt >= message.updatedAt {
                return false
            }
        }
        try await storage.messages.upsert(message)
        return true
    }
}
