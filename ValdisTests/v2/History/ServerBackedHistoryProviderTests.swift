import XCTest
@testable import Valdis

final class ServerBackedHistoryProviderTests: XCTestCase {
    func testEventsFinishWhenProviderDeinitializes() async {
        var provider: ServerBackedHistoryProvider? = ServerBackedHistoryProvider(
            workflowStorage: .testNoop,
            sessionEvents: {
                AsyncStream { _ in }
            }
        )

        let stream = await provider!.events()
        var iterator = stream.makeAsyncIterator()

        provider = nil

        let next = await iterator.next()
        XCTAssertNil(next)
    }

    func testFailurePropagatesToAllSubscribers() async {
        let errorEvent = ServerBackedErrorEvent(message: "boom", details: ["foo": "bar"])
        let expected = HistorySyncError(message: errorEvent.message, details: errorEvent.details)

        let provider = ServerBackedHistoryProvider(
            workflowStorage: .testNoop,
            sessionEvents: {
                AsyncStream { continuation in
                    continuation.yield(.failure(ServerBackedSessionFailure(error: errorEvent)))
                    continuation.finish()
                }
            }
        )

        let firstStream = await provider.events()
        let secondStream = await provider.events()

        let firstTask = Task<[HistorySyncEvent], Never> {
            var iterator = firstStream.makeAsyncIterator()
            var received: [HistorySyncEvent] = []
            while let event = await iterator.next() {
                received.append(event)
            }
            return received
        }

        let secondTask = Task<[HistorySyncEvent], Never> {
            var iterator = secondStream.makeAsyncIterator()
            var received: [HistorySyncEvent] = []
            while let event = await iterator.next() {
                received.append(event)
            }
            return received
        }

        let firstEvents = await firstTask.value
        let secondEvents = await secondTask.value

        XCTAssertEqual(firstEvents, [.failure(expected)])
        XCTAssertEqual(secondEvents, [.failure(expected)])
    }
}
