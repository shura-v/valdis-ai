import Foundation

struct HistorySyncRequestChunker {
    var payloadLimit: Int

    enum Error: Swift.Error, Equatable {
        case messageExceedsLimit(messageID: UUID, payloadBytes: Int, limit: Int)
    }

    func chunk(
        conversationID: UUID,
        cursor: HistorySyncCursor,
        messages: [MessageSnapshot],
        startIndex: Int,
        conversationSnapshot: ConversationSnapshot?
    ) throws -> (chunk: [MessageSnapshot], consumed: Int) {
        guard startIndex < messages.count else {
            return ([], 0)
        }

        if payloadLimit <= 0 {
            let chunk = Array(messages[startIndex...])
            return (chunk, chunk.count)
        }

        var chunk: [MessageSnapshot] = []
        var consumed = 0
        var index = startIndex

        while index < messages.count {
            let candidate = messages[index]
            let proposed = chunk + [candidate]
            let payloadBytes = try payloadSize(
                conversationID: conversationID,
                cursor: cursor,
                messages: proposed,
                conversationSnapshot: conversationSnapshot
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
            consumed += 1
            index += 1
        }

        return (chunk, consumed)
    }

    private func payloadSize(
        conversationID: UUID,
        cursor: HistorySyncCursor,
        messages: [MessageSnapshot],
        conversationSnapshot: ConversationSnapshot?
    ) throws -> Int {
        let request = HistorySyncRequestEvent(
            request_id: IdGenerator.null,
            conversation_id: conversationID,
            cursor: cursor,
            messages: messages,
            conversation: conversationSnapshot,
            payload_limit_bytes: payloadLimit
        )
        let envelope = try RealtimeEventEnvelope(request)
        let payloadObject = try JSONSerialization.jsonObject(with: envelope.payload)
        let object: [String: Any] = [
            "type": envelope.type.rawValue,
            "payload": payloadObject
        ]
        let data = try JSONSerialization.data(withJSONObject: object)
        return data.count
    }
}
