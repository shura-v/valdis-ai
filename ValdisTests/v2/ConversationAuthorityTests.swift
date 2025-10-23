@testable import Valdis
import XCTest

final class ConversationAuthorityTests: XCTestCase {
    func testIsServerBackedReflectsCase() {
        XCTAssertFalse(ConversationAuthority.client.isServerBacked)
        XCTAssertTrue(ConversationAuthority.server.isServerBacked)
    }

    func testRequiresQueueingMatchesServerAuthority() {
        XCTAssertFalse(ConversationAuthority.client.requiresQueueing)
        XCTAssertTrue(ConversationAuthority.server.requiresQueueing)
    }
}
