import Foundation

struct HistorySyncResponseChunker {
    let payloadLimit: Int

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
        var consumed = 0
        var index = startIndex
        var chunkCursor = cursor

        while index < messages.count {
            let candidate = messages[index]
            chunk.append(candidate)
            chunkCursor = HistorySyncCursor(
                lastUpdatedAt: candidate.updatedAt,
                lastMessageID: candidate.id
            )
            let nextIndex = index + 1
            let hasMore = nextIndex < messages.count
            if try fitsLimit(
                requestID: requestID,
                conversationID: conversationID,
                cursor: chunkCursor,
                messages: chunk,
                hasMore: hasMore
            ) {
                consumed += 1
                index += 1
                continue
            }
            chunk.removeLast()
            if let last = chunk.last {
                chunkCursor = HistorySyncCursor(
                    lastUpdatedAt: last.updatedAt,
                    lastMessageID: last.id
                )
            } else {
                chunkCursor = cursor
            }
            if chunk.isEmpty {
                chunk = [candidate]
                consumed = 1
                chunkCursor = HistorySyncCursor(
                    lastUpdatedAt: candidate.updatedAt,
                    lastMessageID: candidate.id
                )
                index += 1
            }
            break
        }

        if chunk.isEmpty, startIndex < messages.count {
            let first = messages[startIndex]
            chunk = [first]
            consumed = 1
            chunkCursor = HistorySyncCursor(
                lastUpdatedAt: first.updatedAt,
                lastMessageID: first.id
            )
        }

        return (chunk, consumed, chunkCursor)
    }

    private func fitsLimit(
        requestID: UUID,
        conversationID: UUID,
        cursor: HistorySyncCursor,
        messages: [MessageSnapshot],
        hasMore: Bool
    ) throws -> Bool {
        guard payloadLimit > 0 else { return true }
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
        return encoded.count <= payloadLimit
    }
}
