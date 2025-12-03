import Foundation

struct HistorySyncRequestChunker {
    var payloadLimit: Int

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

        var chunk: [MessageSnapshot] = []
        var consumed = 0
        var index = startIndex

        while index < messages.count {
            let candidate = messages[index]
            chunk.append(candidate)
            if payloadLimit > 0 {
                let fits = try fitsLimit(
                    conversationID: conversationID,
                    cursor: cursor,
                    messages: chunk,
                    conversationSnapshot: conversationSnapshot
                )
                if fits {
                    consumed += 1
                    index += 1
                    continue
                }
                chunk.removeLast()
                if chunk.isEmpty {
                    chunk = [candidate]
                    consumed = 1
                    index += 1
                }
                break
            } else {
                consumed += 1
                index += 1
            }
        }

        if chunk.isEmpty, startIndex < messages.count {
            chunk = [messages[startIndex]]
            consumed = 1
        }

        return (chunk, consumed)
    }

    private func fitsLimit(
        conversationID: UUID,
        cursor: HistorySyncCursor,
        messages: [MessageSnapshot],
        conversationSnapshot: ConversationSnapshot?
    ) throws -> Bool {
        guard payloadLimit > 0 else { return true }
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
        return data.count <= payloadLimit
    }
}
