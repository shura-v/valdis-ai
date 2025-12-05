import Foundation

struct HistorySyncResponseChunker {
    let payloadLimit: Int

    enum Error: Swift.Error, Equatable {
        case messageExceedsLimit(messageID: UUID, payloadBytes: Int, limit: Int)
    }

    func chunk(
        requestID: UUID,
        conversationID: UUID,
        cursor: HistorySyncCursor,
        messages: [MessageSnapshot],
        startIndex: Int
    ) throws -> (chunk: [MessageSnapshot], consumed: Int, cursor: HistorySyncCursor) {
        guard startIndex < messages.count else {
            return ([], 0, cursor)
        }

        if payloadLimit <= 0 {
            let chunk = Array(messages[startIndex...])
            let chunkCursor = chunk.last.map {
                HistorySyncCursor(lastUpdatedAt: $0.updatedAt, lastMessageID: $0.id)
            } ?? cursor
            return (chunk, chunk.count, chunkCursor)
        }

        var chunk: [MessageSnapshot] = []
        var index = startIndex
        var chunkCursor = cursor

        while index < messages.count {
            let candidate = messages[index]
            let proposed = chunk + [candidate]
            let nextIndex = index + 1
            let hasMore = nextIndex < messages.count
            let payloadBytes = try payloadSize(
                requestID: requestID,
                conversationID: conversationID,
                cursor: cursorFor(proposed, fallback: cursor),
                messages: proposed,
                hasMore: hasMore
            )
            if payloadBytes > payloadLimit {
                if chunk.isEmpty {
                    throw Error.messageExceedsLimit(
                        messageID: candidate.id,
                        payloadBytes: payloadBytes,
                        limit: payloadLimit
                    )
                }
                break
            }
            chunk = proposed
            index += 1
            chunkCursor = cursorFor(chunk, fallback: cursor)
        }

        let consumed = chunk.count
        return (chunk, consumed, chunkCursor)
    }

    private func payloadSize(
        requestID: UUID,
        conversationID: UUID,
        cursor: HistorySyncCursor,
        messages: [MessageSnapshot],
        hasMore: Bool
    ) throws -> Int {
        let response = HistorySyncResponseEvent(
            request_id: requestID,
            conversation_id: conversationID,
            cursor: cursor,
            messages: messages,
            has_more: hasMore
        )
        let envelope = try RealtimeEventEnvelope(response)
        let payloadObject = try JSONSerialization.jsonObject(with: envelope.payload)
        let wrapped: [String: Any] = [
            "type": envelope.type.rawValue,
            "payload": payloadObject
        ]
        let encoded = try JSONSerialization.data(withJSONObject: wrapped)
        return encoded.count
    }

    private func cursorFor(
        _ messages: [MessageSnapshot],
        fallback: HistorySyncCursor
    ) -> HistorySyncCursor {
        guard let last = messages.last else { return fallback }
        return HistorySyncCursor(
            lastUpdatedAt: last.updatedAt,
            lastMessageID: last.id
        )
    }
}
