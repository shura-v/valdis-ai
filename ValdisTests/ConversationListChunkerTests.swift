import XCTest
@testable import Valdis

final class ConversationListChunkerTests: XCTestCase {
    func testSplitsConversationsWithinLimit() throws {
        let limit = 700
        let chunker = ConversationListChunker(payloadLimit: limit)
        let requestID = UUID(uuidString: "40000000-0000-0000-0000-000000000000")!
        let largeTitle = String(repeating: "A", count: 300)
        let conversations: [ConversationDTO] = (0..<5).map { index in
            ConversationDTO(
                id: UUID(uuidString: String(format: "50000000-0000-0000-0000-%012d", index))!,
                title: "\(largeTitle)-\(index)",
                created_at: Date(timeIntervalSince1970: TimeInterval(index)),
                last_activity_at: Date(timeIntervalSince1970: TimeInterval(index)),
                state: .idle,
                is_deleted: false
            )
        }

        let responses = try chunker.chunk(requestID: requestID, conversations: conversations)
        XCTAssertGreaterThan(responses.count, 1)

        let totalConversations = responses.reduce(into: 0) { partial, response in
            partial += response.conversations.count
        }
        XCTAssertEqual(totalConversations, conversations.count)

        for response in responses {
            let envelope = try RealtimeEventEnvelope(response)
            let payloadObject = try JSONSerialization.jsonObject(with: envelope.payload)
            let object: [String: Any] = [
                "type": envelope.type.rawValue,
                "payload": payloadObject
            ]
            let data = try JSONSerialization.data(withJSONObject: object)
            XCTAssertLessThanOrEqual(data.count, limit)
        }

        XCTAssertTrue(responses.dropLast().allSatisfy(\.has_more))
        XCTAssertEqual(responses.last?.has_more, false)
    }

    func testThrowsWhenSingleConversationTooLarge() throws {
        let limit = 256
        let chunker = ConversationListChunker(payloadLimit: limit)
        let requestID = UUID(uuidString: "60000000-0000-0000-0000-000000000000")!
        let largeTitle = String(repeating: "B", count: 4_096)
        let conversation = ConversationDTO(
            id: UUID(uuidString: "70000000-0000-0000-0000-000000000000")!,
            title: largeTitle,
            created_at: Date(),
            last_activity_at: Date(),
            state: .idle,
            is_deleted: false
        )

        XCTAssertThrowsError(try chunker.chunk(requestID: requestID, conversations: [conversation])) { error in
            guard case let ConversationListChunker.Error.conversationExceedsLimit(id, _, limitValue) = error else {
                return XCTFail("Unexpected error \(error)")
            }
            XCTAssertEqual(id, conversation.id)
            XCTAssertEqual(limitValue, limit)
        }
    }
}
