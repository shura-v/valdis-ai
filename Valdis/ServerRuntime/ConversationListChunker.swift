//
//  ConversationListChunker.swift
//  Valdis
//
//  Created by Alexander Vlasov on 3. 12. 2025..
//

import Foundation


struct ConversationListChunker {
    let payloadLimit: Int

    enum Error: Swift.Error, Equatable {
        case conversationExceedsLimit(conversationID: UUID, payloadBytes: Int, limit: Int)
    }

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
            let proposed = chunk + [candidate]
            let hasMore = (index + 1) < conversations.count
            let payloadBytes = try payloadSize(
                requestID: requestID,
                conversations: proposed,
                hasMore: hasMore
            )
            if payloadBytes > payloadLimit {
                if chunk.isEmpty {
                    throw Error.conversationExceedsLimit(
                        conversationID: candidate.id,
                        payloadBytes: payloadBytes,
                        limit: payloadLimit
                    )
                }
                break
            }
            chunk = proposed
            index += 1
        }

        return chunk
    }

    private func payloadSize(
        requestID: UUID,
        conversations: [ConversationDTO],
        hasMore: Bool
    ) throws -> Int {
        let response = ConversationListResponseEvent(
            request_id: requestID,
            conversations: conversations,
            has_more: hasMore
        )
        let encoded = try encode(response)
        return encoded.count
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
