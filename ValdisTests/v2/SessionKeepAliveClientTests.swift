import XCTest
@testable import Valdis

final class SessionKeepAliveClientTests: XCTestCase {
    func testWillDisconnectReleasesLeaseWhenPipelineEnabled() async throws {
        let registry = LegacySessionRegistry()
        let descriptor = ProviderDescriptor(
            id: UUID(),
            kind: .serverBacked,
            baseURL: "https://example.com"
        )

        let factory = LlmCapabilityFactory { _ in StubCapability() }
        let policy = SessionPolicy()
        let capabilitySessions = CapabilitySessionRegistry(
            sessionRegistry: registry,
            llmFactory: factory,
            sttFactory: .unsupported,
            ttsFactory: .unsupported,
            policy: policy
        )
        let capabilitySessionsClient = CapabilitySessionRegistryClient.live(registry: capabilitySessions)

        let client = SessionKeepAliveClient.live(
            registry: registry,
            capabilityFactory: factory,
            policy: policy,
            sessionEvents: capabilitySessionsClient.events
        )

        try await capabilitySessionsClient.updateSelection(
            CapabilitySessionSelection(llm: descriptor)
        )
        try await client.retain(descriptor)

        let key = SessionKey(
            capability: .llm,
            providerID: descriptor.id,
            descriptor: descriptor
        )

        var existing = await registry.existingSession(key: key, as: LlmSession.self)
        XCTAssertNotNil(existing)

        try await capabilitySessionsClient.updateSelection(
            CapabilitySessionSelection(llm: nil)
        )

        try await waitForSessionRelease(registry: registry, key: key)

        existing = await registry.existingSession(key: key, as: LlmSession.self)
        XCTAssertNil(existing)
    }
}

private func waitForSessionRelease(registry: LegacySessionRegistry, key: SessionKey) async throws {
    for _ in 0..<25 {
        if await registry.existingSession(key: key, as: LlmSession.self) == nil {
            return
        }
        try await Task.sleep(nanoseconds: 20_000_000)
    }
}

private struct StubCapability: LlmCapability {
    var modelProvisioning: ModelProvisioning? { nil }
    var conversationsFacet: LlmConversationsFacet? { nil }

    func listModels(_ request: LlmModelListRequest) async throws {
        _ = request
    }

    func createResponse(_ request: LlmInferenceRequest) async throws {
        _ = request
    }

    func cancelResponse(_ cancellation: LlmResponseCancellation) async throws {
        _ = cancellation
    }

    func events() -> AsyncStream<LlmSessionEvent> {
        AsyncStream { continuation in
            continuation.finish()
        }
    }
}
