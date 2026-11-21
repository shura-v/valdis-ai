import XCTest
@testable import Valdis

final class LlmCapabilityFactoryTests: XCTestCase {
    func testHttpWithoutStoredApiTypeFailsRatherThanSelectingADefault() async throws {
        let snapshot = ProviderSnapshot(id: UUID(), capability: .llm, kind: .http, label: "HTTP", baseURL: "https://fixture.invalid")
        let factory = LlmCapabilityFactory.live(conversations: .testValue)
        do {
            _ = try await factory.make(snapshot)
            XCTFail("Expected a missing API type to be rejected")
        } catch let failure as AppError {
            XCTAssertEqual(failure.code, .provider(.misconfigured))
        }
    }

    func testLiveFactoryReturnsServerBackedCapability() async throws {
        let snapshot = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .serverBacked,
            label: "Server-backed",
            baseURL: "wss://example.com"
        )

        let factory = LlmCapabilityFactory.live(
            conversations: .testValue,
            transportFactory: TransportFactory(serverBackedRemote: { _ in StubWebSocketConnection() })
        )

        let (capability, _) = try await factory.make(snapshot)
        XCTAssertTrue(capability is ServerBackedLlmCapability)
    }
}

private struct StubWebSocketConnection: WebSocketConnection {
    let policy: SessionPolicy

    init(policy: SessionPolicy = SessionPolicy()) {
        self.policy = policy
    }

    func send(_ command: TransportCommand) async throws {
        _ = command
    }

    func events() -> AsyncStream<RealtimeSessionEvent> {
        AsyncStream<RealtimeSessionEvent> { continuation in
            continuation.finish()
        }
    }

    func provisioningEvents() -> AsyncStream<ProvisionEvent> {
        AsyncStream<ProvisionEvent> { continuation in
            continuation.finish()
        }
    }

    func cancel(id: TransportCancellation) {
        _ = id
    }

    func shutdown() async {}
}
