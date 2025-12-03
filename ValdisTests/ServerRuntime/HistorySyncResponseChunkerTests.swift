import XCTest
@testable import Valdis

final class HistorySyncResponseChunkerTests: XCTestCase {
    func testChunkerSplitsMessagesWhenPayloadExceedsLimit() throws {
        let conversationID = UUID()
        let requestID = UUID()
        let baseCursor = HistorySyncCursor()
        let baseDate = Date(timeIntervalSince1970: 1_700_000_000)
        let messages: [MessageSnapshot] = (0..<3).map { index in
            MessageSnapshot(
                id: UUID(),
                conversationId: conversationID,
                seq: index,
                role: .assistant,
                text: String(repeating: "chunk-\(index)", count: 32),
                createdAt: baseDate.addingTimeInterval(TimeInterval(index)),
                updatedAt: baseDate.addingTimeInterval(TimeInterval(index))
            )
        }

        let singleSize = try encodedSize(
            requestID: requestID,
            conversationID: conversationID,
            cursor: baseCursor,
            messages: [messages[0]]
        )
        let doubleSize = try encodedSize(
            requestID: requestID,
            conversationID: conversationID,
            cursor: baseCursor,
            messages: Array(messages.prefix(2))
        )
        let payloadLimit = doubleSize - 1
        XCTAssertGreaterThan(payloadLimit, singleSize)

        let chunker = HistorySyncResponseChunker(payloadLimit: payloadLimit)
        let firstChunk = try chunker.chunk(
            requestID: requestID,
            conversationID: conversationID,
            cursor: baseCursor,
            messages: messages,
            startIndex: 0
        )

        XCTAssertEqual(firstChunk.chunk.count, 1)
        XCTAssertEqual(firstChunk.chunk.first?.id, messages[0].id)
        XCTAssertEqual(firstChunk.cursor.lastMessageID, messages[0].id)
        XCTAssertEqual(firstChunk.consumed, 1)

        let secondChunk = try chunker.chunk(
            requestID: requestID,
            conversationID: conversationID,
            cursor: firstChunk.cursor,
            messages: messages,
            startIndex: firstChunk.consumed
        )
        XCTAssertGreaterThanOrEqual(secondChunk.chunk.count, 1)
    }

    func testChunkerReturnsAllMessagesWhenUnlimited() throws {
        let conversationID = UUID()
        let requestID = UUID()
        let baseCursor = HistorySyncCursor(
            lastUpdatedAt: Date(timeIntervalSince1970: 1_700_000_000),
            lastMessageID: UUID()
        )
        let baseDate = baseCursor.lastUpdatedAt.addingTimeInterval(10)
        let messages: [MessageSnapshot] = (0..<2).map { index in
            MessageSnapshot(
                id: UUID(),
                conversationId: conversationID,
                seq: index,
                role: .assistant,
                text: "payload-\(index)",
                createdAt: baseDate.addingTimeInterval(TimeInterval(index)),
                updatedAt: baseDate.addingTimeInterval(TimeInterval(index))
            )
        }

        let chunker = HistorySyncResponseChunker(payloadLimit: 0)
        let result = try chunker.chunk(
            requestID: requestID,
            conversationID: conversationID,
            cursor: baseCursor,
            messages: messages,
            startIndex: 0
        )

        XCTAssertEqual(result.chunk.map(\.id), messages.map(\.id))
        XCTAssertEqual(result.cursor.lastMessageID, messages.last?.id)
        XCTAssertEqual(result.consumed, messages.count)
    }

    private func encodedSize(
        requestID: UUID,
        conversationID: UUID,
        cursor: HistorySyncCursor,
        messages: [MessageSnapshot]
    ) throws -> Int {
        let response = HistorySyncResponseEvent(
            request_id: requestID,
            conversation_id: conversationID,
            cursor: cursor,
            messages: messages
        )
        let envelope = try RealtimeEventEnvelope(response)
        let payloadObject = try JSONSerialization.jsonObject(with: envelope.payload)
        let wrapped: [String: Any] = [
            "type": envelope.type.rawValue,
            "payload": payloadObject
        ]
        return try JSONSerialization.data(withJSONObject: wrapped).count
    }
}
