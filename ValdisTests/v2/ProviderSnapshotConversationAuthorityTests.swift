@testable import Valdis
import XCTest

final class ProviderSnapshotConversationAuthorityTests: XCTestCase {
    func testServerBackedProviderReportsRemoteAuthority() {
        let snapshot = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .serverBacked,
            label: "Server",
            baseURL: "https://example.com"
        )
        XCTAssertEqual(snapshot.conversationAuthority, .remote)
        XCTAssertTrue(snapshot.conversationAuthority.isServerBacked)
        XCTAssertTrue(snapshot.conversationAuthority.requiresQueueing)
    }

    func testClientLedProvidersReportLocalAuthority() {
        let cases: [ProviderKind] = [.ollama, .apple, .whisper]
        for kind in cases {
            let snapshot = ProviderSnapshot(
                id: UUID(),
                capability: .llm,
                kind: kind,
                label: kind.label,
                baseURL: ""
            )
            XCTAssertEqual(snapshot.conversationAuthority, .local, "Expected \(kind) to remain client-led")
            XCTAssertFalse(snapshot.conversationAuthority.isServerBacked)
            XCTAssertFalse(snapshot.conversationAuthority.requiresQueueing)
        }
    }

}
