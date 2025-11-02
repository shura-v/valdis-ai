import XCTest
@testable import Valdis

final class CapabilitySessionStateRegistryTests: XCTestCase {
    func testObserveCapabilityYieldsInitialAndUpdates() async {
        let registry = CapabilitySessionStateRegistry()
        let stream = await registry.observe(capability: .llm)
        var iterator = stream.makeAsyncIterator()

        let initial = await iterator.next()
        XCTAssertEqual(initial?.phase, .idle)
        XCTAssertNil(initial?.connectionId)

        let connectionId = UUID()
        await registry.updateState(for: .llm) { state in
            state.connectionId = connectionId
            state.phase = .connecting
        }

        let updated = await iterator.next()
        XCTAssertEqual(updated?.phase, .connecting)
        XCTAssertEqual(updated?.connectionId, connectionId)
    }

    func testObserveHistoryYieldsInitialAndUpdates() async {
        let registry = CapabilitySessionStateRegistry()
        let stream = await registry.observe(capability: .history)
        var iterator = stream.makeAsyncIterator()

        let initial = await iterator.next()
        XCTAssertEqual(initial?.phase, .idle)
        XCTAssertNil(initial?.connectionId)

        let connectionId = UUID()
        await registry.updateState(for: .history) { state in
            state.connectionId = connectionId
            state.phase = .connected
        }

        let updated = await iterator.next()
        XCTAssertEqual(updated?.phase, .connected)
        XCTAssertEqual(updated?.connectionId, connectionId)
    }

    func testAddBeforeDisconnectHookRequiresActiveConnection() async {
        let registry = CapabilitySessionStateRegistry()

        let missing = await registry.addBeforeDisconnectHook(capability: .llm) {}
        XCTAssertNil(missing)

        let connectionId = UUID()
        await registry.updateState(for: .llm) { state in
            state.connectionId = connectionId
            state.phase = .connected
        }

        let token = await registry.addBeforeDisconnectHook(capability: .llm) {}
        XCTAssertEqual(token?.connectionId, connectionId)
        XCTAssertEqual(token?.capability, .llm)
    }

    func testPublishWillDisconnectAwaitsHooks() async {
        let registry = CapabilitySessionStateRegistry()
        let connectionId = UUID()
        let recorder = HookRecorder()

        await registry.updateState(for: .llm) { state in
            state.connectionId = connectionId
            state.phase = .connected
        }

        _ = await registry.addBeforeDisconnectHook(capability: .llm) {
            await recorder.increment()
        }

        await registry.runBeforeDisconnectHooks(
            capability: .llm,
            connectionId: connectionId,
            reason: .explicitReset
        )

        let count = await recorder.count()
        XCTAssertEqual(count, 1)
    }

    func testRemoveBeforeDisconnectHookSkipsExecution() async {
        let registry = CapabilitySessionStateRegistry()
        let connectionId = UUID()
        let recorder = HookRecorder()

        await registry.updateState(for: .llm) { state in
            state.connectionId = connectionId
            state.phase = .connected
        }

        let token = await registry.addBeforeDisconnectHook(capability: .llm) {
            await recorder.increment()
        }

        if let token {
            await registry.removeBeforeDisconnectHook(token)
        }

        await registry.runBeforeDisconnectHooks(
            capability: .llm,
            connectionId: connectionId,
            reason: .explicitReset
        )

        let count = await recorder.count()
        XCTAssertEqual(count, 0)
    }

    func testClearDisconnectHooksSkipsExecution() async {
        let registry = CapabilitySessionStateRegistry()
        let connectionId = UUID()
        let recorder = HookRecorder()

        await registry.updateState(for: .llm) { state in
            state.connectionId = connectionId
            state.phase = .connected
        }

        _ = await registry.addBeforeDisconnectHook(capability: .llm) {
            await recorder.increment()
        }

        await registry.clearDisconnectHooks(capability: .llm, connectionId: connectionId)
        await registry.runBeforeDisconnectHooks(
            capability: .llm,
            connectionId: connectionId,
            reason: .explicitReset
        )

        let count = await recorder.count()
        XCTAssertEqual(count, 0)
    }
}

private actor HookRecorder {
    private var storage = 0

    func increment() {
        storage += 1
    }

    func count() -> Int {
        storage
    }
}
