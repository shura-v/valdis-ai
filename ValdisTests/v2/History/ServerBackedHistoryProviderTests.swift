import Foundation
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
        let (sessionStream, _) = AsyncStream.makeStream(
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

        // Drop the last strong reference; provider should deallocate promptly
        provider = nil

        // Give deinit/termination bag a chance to run
        await Task.yield()

        // The consumer side should observe completion even if the session stream never finishes
        let completion = await iterator.next()
        XCTAssertNil(completion)

        // And the provider should be fully released
        XCTAssertNil(weakProvider)
    }

    func testEventsDoesNotRestartSessionTaskAfterTermination() async {
        let errorEvent = ServerBackedErrorEvent(message: "boom", details: ["foo": "bar"])
        let expected = HistorySyncError(message: errorEvent.message, details: errorEvent.details)

        final class LockedCounter: @unchecked Sendable {
            private let lock = NSLock()
            private var value = 0
            func inc() { lock.lock(); value += 1; lock.unlock() }
            func get() -> Int { lock.lock(); let v = value; lock.unlock(); return v }
        }
        let counter = LockedCounter()

        let provider = ServerBackedHistoryProvider(
            workflowStorage: .testNoop,
            sessionEvents: {
                counter.inc()
                return AsyncStream { continuation in
                    continuation.yield(.failure(ServerBackedSessionFailure(error: errorEvent)))
                    continuation.finish()
                }
            }
        )

        let firstStream = await provider.events()
        var firstIterator = firstStream.makeAsyncIterator()

        let firstEvent = await firstIterator.next()
        XCTAssertEqual(firstEvent, .failure(expected))

        let firstCompletion = await firstIterator.next()
        XCTAssertNil(firstCompletion)

        await Task.yield()

        XCTAssertEqual(counter.get(), 1)

        let secondStream = await provider.events()
        var secondIterator = secondStream.makeAsyncIterator()

        let secondEvent = await secondIterator.next()
        XCTAssertEqual(secondEvent, .failure(expected))

        let secondCompletion = await secondIterator.next()
        XCTAssertNil(secondCompletion)

        await Task.yield()

        XCTAssertEqual(counter.get(), 1)
    }
}
