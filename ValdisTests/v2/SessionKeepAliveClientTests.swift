import XCTest
@testable import Valdis

final class SessionKeepAliveClientTests: XCTestCase {
    func testWillDisconnectReleasesLeaseWhenPipelineEnabled() async throws {
        let legacyRegistry = LegacySessionRegistry()
        let descriptor = ProviderDescriptor(
            id: UUID(),
            kind: .serverBacked,
            baseURL: "https://example.com"
        )
        let snapshot = ProviderSnapshot(
            id: descriptor.id,
            capability: .llm,
            kind: descriptor.kind,
            label: descriptor.kind.label,
            baseURL: descriptor.baseURL,
            authKind: descriptor.authKind,
            keychainRef: descriptor.keychainRef,
            updatedAt: Date(timeIntervalSince1970: 0)
        )

        let factory = LlmCapabilityFactory { _ in StubCapability() }
        let policy = SessionPolicy()
        let capabilitySessions = CapabilitySessionRegistry(
            sessionRegistry: CapabilitySessionStateRegistry(),
            llmFactory: factory,
            sttFactory: .unsupported,
            ttsFactory: .unsupported,
            historyFactory: HistoryCapabilityFactory { _ in
                HistorySession(mode: .noop)
            },
            policy: policy
        )
        let capabilitySessionsClient = CapabilitySessionRegistryClient.live(registry: capabilitySessions)

        let client = SessionKeepAliveClient.live(
            registry: legacyRegistry,
            capabilityFactory: factory,
            policy: policy,
            sessionEvents: capabilitySessionsClient.events
        )

        await Task.yield()

        try await capabilitySessionsClient.updateSelection(
            CapabilitySessionSelection(llm: snapshot)
        )
        try await client.retain(descriptor)

        let key = SessionKey(
            capability: .llm,
            providerID: descriptor.id,
            descriptor: descriptor
        )

        var existing = await legacyRegistry.existingSession(key: key, as: LlmSession.self)
        XCTAssertNotNil(existing)

        try await capabilitySessionsClient.updateSelection(
            CapabilitySessionSelection(llm: nil)
        )

        try await waitForSessionRelease(registry: legacyRegistry, key: key)

        existing = await legacyRegistry.existingSession(key: key, as: LlmSession.self)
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

    func listModels(_ request: LlmModelListRequest) async throws -> [String] {
        _ = request
        return []
    }

    func createResponse(_ request: LlmInferenceRequest) async throws -> LlmResponseResult {
        .cancelled(
            ConversationResponseCancelledEvent(
                conversationID: request.conversationID,
                responseID: request.responseID,
                updatedAt: Date()
            )
        )
    }

    func cancelResponse(_ cancellation: LlmResponseCancellation) async throws {
        _ = cancellation
    }
}
