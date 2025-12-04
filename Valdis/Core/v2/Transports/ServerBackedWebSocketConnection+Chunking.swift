import Foundation

extension ServerBackedWebSocketConnection {
    typealias ChunkedEnvelopeResult = (envelopes: [RealtimeEventEnvelope], historyChunkInfo: (requestID: UUID, chunkCount: Int)?)

    internal func chunkedEnvelopes(for envelope: RealtimeEventEnvelope) throws -> ChunkedEnvelopeResult {
        switch envelope.type {
        case .historySyncRequest:
            guard let request = envelope.decode(HistorySyncRequestEvent.self) else { return ([envelope], nil) }
            let chunks = try chunker.chunkHistoryRequest(request)
            let envelopes = try chunks.map(RealtimeEventEnvelope.init)
            return (envelopes, (request.request_id, chunks.count))

        case .conversationListRequest:
            guard let request = envelope.decode(ConversationListRequestEvent.self) else { return ([envelope], nil) }
            let updated = chunker.rewriteConversationListRequest(request)
            return ([try RealtimeEventEnvelope(updated)], nil)

        default:
            return ([envelope], nil)
        }
    }

    internal func sendRealtimeEnvelope(
        _ envelope: RealtimeEventEnvelope,
        over task: URLSessionWebSocketTask
    ) async throws {
        logOutbound(envelope)
        let data = try encodeEnvelope(envelope)
        let payloadBytes = data.count
        if let string = String(data: data, encoding: .utf8) {
            try await task.send(.string(string))
        } else {
            try await task.send(.data(data))
        }
        trackPendingSend(
            envelope,
            payloadBytes: payloadBytes,
            payloadLimitBytes: snapshot.realtimePayloadLimitBytes
        )
    }

    internal func processInboundEnvelope(_ envelope: RealtimeEventEnvelope) async -> RealtimeEventEnvelope? {
        switch envelope.type {
        case .historySyncResponse:
            guard let payload = envelope.decode(HistorySyncResponseEvent.self) else { return envelope }
            guard let merged = await chunkAccumulator.accumulateHistoryResponse(payload) else { return nil }
            let shouldEmit = await outgoingHistoryChunks.shouldEmit(requestID: payload.request_id)
            guard shouldEmit else { return nil }
            return try? RealtimeEventEnvelope(merged)

        case .conversationListResponse:
            guard let payload = envelope.decode(ConversationListResponseEvent.self) else { return envelope }
            guard let merged = await chunkAccumulator.accumulateConversationListResponse(payload) else { return nil }
            return try? RealtimeEventEnvelope(merged)

        default:
            return envelope
        }
    }
}

private extension ServerBackedWebSocketConnection {
    func encodeEnvelope(_ envelope: RealtimeEventEnvelope) throws -> Data {
        let payloadObject = try JSONSerialization.jsonObject(with: envelope.payload)
        let object: [String: Any] = [
            "type": envelope.type.rawValue,
            "payload": payloadObject
        ]
        return try JSONSerialization.data(withJSONObject: object)
    }
}


struct ServerBackedRealtimeChunker {
    var providerLimit: Int

    internal func chunkHistoryRequest(_ request: HistorySyncRequestEvent) throws -> [HistorySyncRequestEvent] {
        let payloadLimit = normalizedLimit(existing: request.payload_limit_bytes)
        let chunker = HistorySyncRequestChunker(payloadLimit: payloadLimit)
        var startIndex = request.messages.startIndex
        var chunks: [HistorySyncRequestEvent] = []
        var chunkIndex = 0

        if request.messages.isEmpty {
            return [
                HistorySyncRequestEvent(
                    request_id: request.request_id,
                    conversation_id: request.conversation_id,
                    cursor: request.cursor,
                    messages: [],
                    conversation: request.conversation,
                    payload_limit_bytes: payloadLimit
                )
            ]
        }

        repeat {
            let snapshot = chunkIndex == 0 ? request.conversation : nil
            let result = try chunker.chunk(
                conversationID: request.conversation_id,
                cursor: request.cursor,
                messages: request.messages,
                startIndex: startIndex,
                conversationSnapshot: snapshot
            )
            guard result.consumed > 0 else { break }
            startIndex += result.consumed
            chunkIndex += 1

            let chunk = HistorySyncRequestEvent(
                request_id: request.request_id,
                conversation_id: request.conversation_id,
                cursor: request.cursor,
                messages: result.chunk,
                conversation: snapshot,
                payload_limit_bytes: payloadLimit
            )
            chunks.append(chunk)
        } while startIndex < request.messages.count

        if chunks.isEmpty {
            let fallback = HistorySyncRequestEvent(
                request_id: request.request_id,
                conversation_id: request.conversation_id,
                cursor: request.cursor,
                messages: [],
                conversation: request.conversation,
                payload_limit_bytes: payloadLimit
            )
            return [fallback]
        }

        return chunks
    }

    internal func rewriteConversationListRequest(
        _ request: ConversationListRequestEvent
    ) -> ConversationListRequestEvent {
        ConversationListRequestEvent(
            request_id: request.request_id,
            payload_limit_bytes: normalizedLimit(existing: request.payload_limit_bytes)
        )
    }

    private func normalizedLimit(existing: Int) -> Int {
        switch (providerLimit > 0, existing > 0) {
        case (true, true):
            return min(providerLimit, existing)
        case (true, false):
            return providerLimit
        case (false, true):
            return existing
        case (false, false):
            return 0
        }
    }
}

actor ServerBackedRealtimeChunkAccumulator {
    private struct PendingHistoryResponse {
        var conversationID: UUID
        var cursor: HistorySyncCursor
        var messages: [MessageSnapshot]
    }

    private struct PendingConversationListResponse {
        var conversations: [ConversationDTO]
    }

    private var historyResponses: [UUID: PendingHistoryResponse] = [:]
    private var conversationListResponses: [UUID: PendingConversationListResponse] = [:]

    internal func accumulateHistoryResponse(_ response: HistorySyncResponseEvent) -> HistorySyncResponseEvent? {
        if response.has_more {
            var pending = historyResponses[response.request_id] ?? PendingHistoryResponse(
                conversationID: response.conversation_id,
                cursor: response.cursor,
                messages: []
            )
            pending.messages.append(contentsOf: response.messages)
            pending.cursor = response.cursor
            historyResponses[response.request_id] = pending
            return nil
        }

        if var pending = historyResponses.removeValue(forKey: response.request_id) {
            pending.messages.append(contentsOf: response.messages)
            pending.cursor = response.cursor
            return HistorySyncResponseEvent(
                request_id: response.request_id,
                conversation_id: pending.conversationID,
                cursor: pending.cursor,
                messages: pending.messages,
                has_more: false
            )
        }

        return response
    }

    internal func accumulateConversationListResponse(
        _ response: ConversationListResponseEvent
    ) -> ConversationListResponseEvent? {
        if response.has_more {
            var pending = conversationListResponses[response.request_id] ?? PendingConversationListResponse(
                conversations: []
            )
            pending.conversations.append(contentsOf: response.conversations)
            conversationListResponses[response.request_id] = pending
            return nil
        }

        if var pending = conversationListResponses.removeValue(forKey: response.request_id) {
            pending.conversations.append(contentsOf: response.conversations)
            return ConversationListResponseEvent(
                request_id: response.request_id,
                conversations: pending.conversations,
                has_more: false
            )
        }

        return response
    }

    internal func reset() {
        historyResponses.removeAll()
        conversationListResponses.removeAll()
    }
}
