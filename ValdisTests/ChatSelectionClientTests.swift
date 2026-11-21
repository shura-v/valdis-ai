import XCTest
@testable import Valdis

final class ChatSelectionClientTests: XCTestCase {
    func testRetiringSessionCannotServeNewSelectionOrDeletedConnection() async {
        let retiring = ProviderSnapshot(id: UUID(), capability: .llm, kind: .serverBacked,
                                       label: "Server A", baseURL: "https://a.invalid")
        let selected = ProviderSnapshot(id: UUID(), capability: .llm, kind: .http,
                                       label: "HTTP B", baseURL: "https://b.invalid", apiType: .responses)
        let selection = RoleSelectionRecord(capability: .llm, instanceId: selected.id,
                                           resourceID: "model-b", paramsJSON: Data(), updatedAt: Date())
        var sessions = CapabilitySessionsClient.noop
        sessions.current = { _ in SessionState(capability: .llm, provider: retiring, phase: .disconnecting) }
        let switching = ChatSelectionClient.live(capabilitySessions: sessions, snapshot: { selection }, providerLookup: { _ in selected })
        let context = await switching.llmContext()
        XCTAssertEqual(context.selection?.resourceID, "model-b")
        XCTAssertNil(context.provider)

        let deleted = ChatSelectionClient.live(capabilitySessions: sessions, snapshot: { nil }, providerLookup: { _ in nil })
        let afterDelete = await deleted.llmContext()
        XCTAssertNil(afterDelete.provider)
    }
}
