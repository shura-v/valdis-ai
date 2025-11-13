import XCTest
@testable import Valdis

final class CapabilitySessionStateRegistryTests: XCTestCase {
    func testObserveCapabilityYieldsInitialAndUpdates() async {
        let registry = CapabilitySessionStateRegistry()
        let stream = await registry.observe(capability: .llm)
        var iterator = stream.makeAsyncIterator()

        let initial = await iterator.next()
        XCTAssertEqual(initial?.phase, .idle)
        let connectionId = UUID()
        await registry.setConnectionKey(connectionId, for: .llm)
        await registry.updateState(for: .llm) { state in
            state.phase = .connecting
        }

        let updated = await iterator.next()
        XCTAssertEqual(updated?.phase, .connecting)
    }

}
