@testable import Valdis
import XCTest

final class ConversationAuthorityTests: XCTestCase {
    func testIsServerBackedReflectsCase() {
        XCTAssertFalse(ConversationAuthority.local.isServerBacked)
        XCTAssertTrue(ConversationAuthority.remote.isServerBacked)
    }

    func testRequiresQueueingMatchesServerAuthority() {
        XCTAssertFalse(ConversationAuthority.local.requiresQueueing)
        XCTAssertTrue(ConversationAuthority.remote.requiresQueueing)
    }
}
