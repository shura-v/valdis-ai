//
//  ConversationListChunker.swift
//  Valdis
//
//  Created by Alexander Vlasov on 3. 12. 2025..
//

import Foundation


struct ConversationListChunker {
    let payloadLimit: Int

    func chunk(
        requestID: UUID,
        conversations: [ConversationDTO]
    ) throws -> [ConversationListResponseEvent] {
        guard conversations.isEmpty == false else {
            return [
                ConversationListResponseEvent(
                    request_id: requestID,
                    conversations: [],
                    has_more: false
                )
            ]
        }

        var events: [ConversationListResponseEvent] = []
        var startIndex = conversations.startIndex

        repeat {
            let chunk = try nextChunk(
                requestID: requestID,
                conversations: conversations,
                startIndex: startIndex
            )
            startIndex += chunk.count
            let hasMore = startIndex < conversations.count
            events.append(
                ConversationListResponseEvent(
                    request_id: requestID,
                    conversations: chunk,
                    has_more: hasMore
                )
            )
        } while startIndex < conversations.count

        return events
    }

    private func nextChunk(
        requestID: UUID,
        conversations: [ConversationDTO],
        startIndex: Int
    ) throws -> [ConversationDTO] {
        guard startIndex < conversations.count else { return [] }

        if payloadLimit <= 0 {
            return Array(conversations[startIndex...])
        }

        var chunk: [ConversationDTO] = []
        var index = startIndex

        while index < conversations.count {
            let candidate = conversations[index]
            chunk.append(candidate)
            let hasMore = (index + 1) < conversations.count
            let fits = try chunkFitsLimit(
                requestID: requestID,
                conversations: chunk,
                hasMore: hasMore
            )
            if fits {
                index += 1
                continue
            }
            chunk.removeLast()
            if chunk.isEmpty {
                chunk = [candidate]
                index += 1
            }
            break
        }

        if chunk.isEmpty {
            chunk = [conversations[startIndex]]
        }

        return chunk
    }

    private func chunkFitsLimit(
        requestID: UUID,
        conversations: [ConversationDTO],
        hasMore: Bool
    ) throws -> Bool {
        let response = ConversationListResponseEvent(
            request_id: requestID,
            conversations: conversations,
            has_more: hasMore
        )
        let encoded = try encode(response)
        return encoded.count <= payloadLimit
    }

    private func encode(_ response: ConversationListResponseEvent) throws -> Data {
        let envelope = try RealtimeEventEnvelope(response)
        let payloadObject = try JSONSerialization.jsonObject(with: envelope.payload)
        let object: [String: Any] = [
            "type": envelope.type.rawValue,
            "payload": payloadObject
        ]
        return try JSONSerialization.data(withJSONObject: object)
    }
}
