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

    func testSessionEventsDrainAfterReleasingStrongReference() async {
        let errorEvent = ServerBackedErrorEvent(message: "boom", details: ["foo": "bar"])
        let expected = HistorySyncError(message: errorEvent.message, details: errorEvent.details)

        let (sessionStream, sessionContinuation) = AsyncStream.makeStream(
            of: ServerBackedSessionEvent.self,
            bufferingPolicy: .unbounded
        )

        var provider: ServerBackedHistoryProvider? = ServerBackedHistoryProvider(
            workflowStorage: .testNoop,
            sessionEvents: { sessionStream }
        )

        weak var weakProvider = provider

        let eventsStream = await provider!.events()
        var iterator = eventsStream.makeAsyncIterator()

        await Task.yield()

        provider = nil

        let providerHeldBeforeFinish = weakProvider
        XCTAssertNotNil(providerHeldBeforeFinish)

        sessionContinuation.yield(.failure(ServerBackedSessionFailure(error: errorEvent)))
        sessionContinuation.finish()

        let firstEvent = await iterator.next()
        guard let firstEvent else {
            XCTFail("Expected failure event")
            return
        }
        XCTAssertEqual(firstEvent, .failure(expected))

        let secondEvent = await iterator.next()
        XCTAssertNil(secondEvent)

        await Task.yield()

        let providerAfterFinish = weakProvider
        XCTAssertNil(providerAfterFinish)
    }
}
