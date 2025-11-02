import XCTest
@testable import Valdis

final class CapabilitySessionsClientHistoryTests: XCTestCase {
    func testHistorySessionStateStreamAndHooks() async throws {
        let stateRegistry = CapabilitySessionStateRegistry()
        let registry = CapabilitySessionRegistry(
            sessionRegistry: stateRegistry,
            llmFactory: .unsupported,
            sttFactory: .unsupported,
            ttsFactory: .unsupported,
            historyFactory: HistoryCapabilityFactory { descriptor in
                HistorySession(descriptor: descriptor, mode: .noop)
            },
            policy: SessionPolicy()
        )

        let client = CapabilitySessionsClient.live(
            registry: registry,
            stateRegistry: stateRegistry
        )

        let descriptor = ProviderDescriptor(
            id: UUID(),
            kind: .serverBacked,
            baseURL: "https://history.example.com"
        )
        let snapshot = ProviderSnapshot(
            id: descriptor.id,
            capability: .history,
            kind: descriptor.kind,
            label: "History Provider",
            baseURL: descriptor.baseURL,
            authKind: descriptor.authKind,
            keychainRef: descriptor.keychainRef,
            updatedAt: Date(timeIntervalSince1970: 0)
        )

        let stream = client.observe(.history)
        var iterator = stream.makeAsyncIterator()

        let idle = await iterator.next()
        XCTAssertEqual(idle?.phase, .idle)
        XCTAssertNil(idle?.provider)

        try await registry.updateSelection(CapabilitySessionSelection(history: snapshot))

        let connecting = await iterator.next()
        XCTAssertEqual(connecting?.phase, .connecting)
        XCTAssertEqual(connecting?.provider?.id, snapshot.id)

        let connected = await iterator.next()
        XCTAssertEqual(connected?.phase, .connected)
        XCTAssertEqual(connected?.provider?.id, snapshot.id)

        let current = await client.current(.history)
        XCTAssertEqual(current?.phase, .connected)
        XCTAssertEqual(current?.provider?.id, snapshot.id)

        let recorder = HookRecorder()
        let token = await client.addBeforeDisconnectHook(.history) {
            await recorder.increment()
        }
        XCTAssertNotNil(token)

        await registry.reset(capability: .history)

        let disconnecting = await iterator.next()
        XCTAssertEqual(disconnecting?.phase, .disconnecting)
        XCTAssertEqual(disconnecting?.provider?.id, snapshot.id)

        let backToIdle = await iterator.next()
        XCTAssertEqual(backToIdle?.phase, .idle)
        XCTAssertNil(backToIdle?.provider)

        let count = await recorder.count()
        XCTAssertEqual(count, 1)
    }
}

private actor HookRecorder {
    private var value = 0

    func increment() {
        value += 1
    }

    func count() -> Int {
        value
    }
}
