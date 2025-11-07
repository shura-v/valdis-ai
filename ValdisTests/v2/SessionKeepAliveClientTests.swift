import XCTest
@testable import Valdis

final class SessionKeepAliveClientTests: XCTestCase {
    func testReleaseResetsWhenLastLeaseReleased() async throws {
        let recorder = ResetRecorder()
        let client = SessionKeepAliveClient.live(
            capabilitySessions: .test(resetRecorder: recorder)
        )
        let provider = makeSnapshot()

        try await client.retain(provider)
        await client.release(provider)

        let calls = await recorder.values()
        XCTAssertEqual(calls, [.llm])
    }

    func testReleaseDoesNotResetWhileLeaseStillActive() async throws {
        let recorder = ResetRecorder()
        let client = SessionKeepAliveClient.live(
            capabilitySessions: .test(resetRecorder: recorder)
        )
        let provider = makeSnapshot()

        try await client.retain(provider)
        try await client.retain(provider)
        await client.release(provider)

        var calls = await recorder.values()
        XCTAssertTrue(calls.isEmpty)

        await client.release(provider)

        calls = await recorder.values()
        XCTAssertEqual(calls, [.llm])
    }

    func testResetClearsAllLeases() async throws {
        let recorder = ResetRecorder()
        let client = SessionKeepAliveClient.live(
            capabilitySessions: .test(resetRecorder: recorder)
        )
        let provider = makeSnapshot()

        try await client.retain(provider)
        await client.reset()

        var calls = await recorder.values()
        XCTAssertEqual(calls, [.llm])

        await client.reset()

        calls = await recorder.values()
        XCTAssertEqual(calls, [.llm, .llm])
    }

    func testReleaseUnknownProviderDoesNothing() async throws {
        let recorder = ResetRecorder()
        let client = SessionKeepAliveClient.live(
            capabilitySessions: .test(resetRecorder: recorder)
        )
        let provider = makeSnapshot()

        await client.release(provider)

        let calls = await recorder.values()
        XCTAssertTrue(calls.isEmpty)
    }
}

private actor ResetRecorder {
    private var capabilities: [Capability] = []

    func record(_ capability: Capability) {
        capabilities.append(capability)
    }

    func values() -> [Capability] {
        capabilities
    }
}

private extension CapabilitySessionsClient {
    static func test(resetRecorder: ResetRecorder) -> Self {
        Self(
            current: { _ in nil },
            observeStream: { _, _ in AsyncStream { $0.finish() } },
            withLlmSession: { _, _ in },
            withLlmLease: { _, _ in },
            withSttSession: { _, _ in },
            withTtsSession: { _, _ in },
            withHistorySession: { _, _ in },
            addBeforeDisconnectHook: { _, _ in nil },
            removeBeforeDisconnectHook: { _ in },
            updateSelection: { _ in },
            reset: { capability in
                await resetRecorder.record(capability)
            }
        )
    }
}

private func makeSnapshot(
    id: UUID = UUID(),
    kind: ProviderKind = .serverBacked,
    baseURL: String = "https://example.com",
    label: String = "Server Backed"
) -> ProviderSnapshot {
    ProviderSnapshot(
        id: id,
        capability: .llm,
        kind: kind,
        label: label,
        baseURL: baseURL,
        authKind: .bearer,
        keychainRef: "",
        credentials: nil,
        updatedAt: Date(timeIntervalSince1970: 0)
    )
}
