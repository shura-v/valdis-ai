@testable import Valdis
import XCTest

final class ProviderDescriptorConversationAuthorityTests: XCTestCase {
    func testServerBackedProviderReportsServerAuthority() {
        let descriptor = ProviderDescriptor(id: UUID(), kind: .serverBacked)
        XCTAssertEqual(descriptor.conversationAuthority, .server)
        XCTAssertTrue(descriptor.conversationAuthority.isServerBacked)
        XCTAssertTrue(descriptor.conversationAuthority.requiresQueueing)
    }

    func testClientLedProvidersReportClientAuthority() {
        let cases: [ProviderKind] = [.ollama, .apple, .whisper]
        for kind in cases {
            let descriptor = ProviderDescriptor(id: UUID(), kind: kind)
            XCTAssertEqual(descriptor.conversationAuthority, .client, "Expected \(kind) to remain client-led")
            XCTAssertFalse(descriptor.conversationAuthority.isServerBacked)
            XCTAssertFalse(descriptor.conversationAuthority.requiresQueueing)
        }
    }
}
