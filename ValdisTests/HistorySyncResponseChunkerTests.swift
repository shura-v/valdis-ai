import XCTest
@testable import Valdis

final class HistorySyncResponseChunkerTests: XCTestCase {
    func testSplitsResponsesWithinLimit() throws {
        let limit = 1000
        let chunker = HistorySyncResponseChunker(payloadLimit: limit)
        let conversationID = UUID(uuidString: "80000000-0000-0000-0000-000000000000")!
        let requestID = UUID(uuidString: "90000000-0000-0000-0000-000000000000")!
        let cursor = HistorySyncCursor(lastUpdatedAt: Date(timeIntervalSince1970: 0))
        let largeText = String(repeating: "C", count: 300)
        let messages: [MessageSnapshot] = (0..<4).map { index in
            MessageSnapshot(
                id: UUID(uuidString: String(format: "A0000000-0000-0000-0000-%012d", index))!,
                conversationId: conversationID,
                seq: index,
                role: .user,
                text: "\(largeText)-\(index)",
                createdAt: Date(timeIntervalSince1970: Double(index)),
                updatedAt: Date(timeIntervalSince1970: Double(index))
            )
        }

        var start = messages.startIndex
        var chunks: [[MessageSnapshot]] = []
        var consumedTotal = 0
        var chunkCursor = cursor

        repeat {
            let result = try chunker.chunk(
                requestID: requestID,
                conversationID: conversationID,
                cursor: chunkCursor,
                messages: messages,
                startIndex: start
            )
            guard result.consumed > 0 else { break }
            chunks.append(result.chunk)
            start += result.consumed
            consumedTotal += result.consumed
            chunkCursor = result.cursor
        } while start < messages.count

        XCTAssertGreaterThan(chunks.count, 1)
        XCTAssertEqual(consumedTotal, messages.count)

        for (idx, chunk) in chunks.enumerated() {
            let response = HistorySyncResponseEvent(
                request_id: requestID,
                conversation_id: conversationID,
                cursor: HistorySyncCursor(
                    lastUpdatedAt: chunk.last?.updatedAt ?? cursor.lastUpdatedAt,
                    lastMessageID: chunk.last?.id
                ),
                messages: chunk,
                has_more: idx < chunks.count - 1
            )
            let envelope = try RealtimeEventEnvelope(response)
            let payloadObject = try JSONSerialization.jsonObject(with: envelope.payload)
            let object: [String: Any] = [
                "type": envelope.type.rawValue,
                "payload": payloadObject
            ]
            let data = try JSONSerialization.data(withJSONObject: object)
            XCTAssertLessThanOrEqual(data.count, limit)
        }
    }

    func testThrowsWhenSingleMessageTooLarge() throws {
        let limit = 256
        let chunker = HistorySyncResponseChunker(payloadLimit: limit)
        let conversationID = UUID(uuidString: "B0000000-0000-0000-0000-000000000000")!
        let requestID = UUID(uuidString: "C0000000-0000-0000-0000-000000000000")!
        let cursor = HistorySyncCursor(lastUpdatedAt: Date(timeIntervalSince1970: 0))
        let hugeText = String(repeating: "D", count: 8_192)
        let message = MessageSnapshot(
            id: UUID(uuidString: "D0000000-0000-0000-0000-000000000000")!,
            conversationId: conversationID,
            seq: 0,
            role: .user,
            text: hugeText,
            createdAt: Date(),
            updatedAt: Date()
        )

        XCTAssertThrowsError(
            try chunker.chunk(
                requestID: requestID,
                conversationID: conversationID,
                cursor: cursor,
                messages: [message],
                startIndex: 0
            )
        ) { error in
            guard case let HistorySyncResponseChunker.Error.messageExceedsLimit(messageID, _, limitValue) = error else {
                return XCTFail("Unexpected error \(error)")
            }
            XCTAssertEqual(messageID, message.id)
            XCTAssertEqual(limitValue, limit)
        }
    }
}
