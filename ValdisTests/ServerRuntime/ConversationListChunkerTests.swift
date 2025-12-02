import XCTest
@testable import Valdis

final class ConversationListChunkerTests: XCTestCase {
    func testChunkerSplitsConversationsWhenExceedingLimit() throws {
        let baseDate = Date()
        let conversations: [ConversationDTO] = (0..<5).map { index in
            ConversationDTO(
                id: UUID(),
                title: String(repeating: "chunk-\(index)", count: 32),
                created_at: baseDate.addingTimeInterval(TimeInterval(index)),
                last_activity_at: baseDate.addingTimeInterval(TimeInterval(index + 10)),
                state: .idle
            )
        }
        let requestID = UUID()
        let pairResponse = ConversationListResponseEvent(
            request_id: requestID,
            conversations: Array(conversations.prefix(2)),
            has_more: true
        )
        let pairSize = try encode(pairResponse)
        let payloadLimit = pairSize - 1
        XCTAssertGreaterThan(payloadLimit, try encode(ConversationListResponseEvent(
            request_id: requestID,
            conversations: [conversations[0]],
            has_more: true
        )))
        let chunker = ConversationListChunker(payloadLimit: payloadLimit)
        let responses = try chunker.chunk(requestID: requestID, conversations: conversations)
        XCTAssertGreaterThan(responses.count, 1)
        XCTAssertTrue(responses.dropLast().allSatisfy(\.has_more))
        XCTAssertFalse(responses.last?.has_more ?? true)

        let encodedSizes = try responses.map { try encode($0) }
        XCTAssertTrue(encodedSizes.allSatisfy { $0 <= payloadLimit })

        let mergedIDs = responses.flatMap { $0.conversations.map(\.id) }
        XCTAssertEqual(mergedIDs, conversations.map(\.id))
    }

    func testChunkerReturnsSingleEmptyChunkWhenNoConversations() throws {
        let chunker = ConversationListChunker(payloadLimit: 128)
        let requestID = UUID()
        let responses = try chunker.chunk(requestID: requestID, conversations: [])
        XCTAssertEqual(responses.count, 1)
        XCTAssertFalse(responses[0].has_more)
        XCTAssertTrue(responses[0].conversations.isEmpty)
    }

    private func encode(_ response: ConversationListResponseEvent) throws -> Int {
        let envelope = try RealtimeEventEnvelope(response)
        let payloadObject = try JSONSerialization.jsonObject(with: envelope.payload)
        let wrapped: [String: Any] = [
            "type": envelope.type.rawValue,
            "payload": payloadObject
        ]
        return try JSONSerialization.data(withJSONObject: wrapped).count
    }
}
