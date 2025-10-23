@testable import Valdis
import XCTest

final class ConversationOpTests: XCTestCase {
    func testConversationIDAlwaysMatchesPayload() {
        let identifier = UUID()
        let create = ConversationOp.create(id: identifier, title: "Example")
        XCTAssertEqual(create.conversationID, identifier)

        let delete = ConversationOp.delete(id: identifier)
        XCTAssertEqual(delete.conversationID, identifier)
    }

    func testEqualityComparesPayloads() {
        let identifier = UUID()
        XCTAssertEqual(
            ConversationOp.create(id: identifier, title: "Title"),
            ConversationOp.create(id: identifier, title: "Title")
        )
        XCTAssertNotEqual(
            ConversationOp.create(id: identifier, title: "First"),
            ConversationOp.create(id: identifier, title: "Second")
        )
        XCTAssertEqual(
            ConversationOp.delete(id: identifier),
            ConversationOp.delete(id: identifier)
        )
    }
}
