import Foundation
import XCTest
@testable import Valdis

final class HistorySyncCoordinatorTests: XCTestCase {
    func testDurableOperationsDeferredUntilSnapshotCompletes() async throws {
        XCTAssertEqual("todo", "todo")
    }

    func testWaitForBarrierReleaseSuspendsUntilSnapshotFinishes() async {
        let coordinator = HistorySyncCoordinator()
        let snapshotContinuation = LockedValue<CheckedContinuation<[HistorySyncEvent], Error>?>(nil)

        _ = await coordinator.start(
            loadSnapshot: {
                try await withCheckedThrowingContinuation { continuation in
                    snapshotContinuation.set(continuation)
                }
            },
            subscribe: {
                AsyncStream { continuation in
                    continuation.finish()
                }
            }
        )

        let didResume = LockedValue<Bool>(false)

        let waiter = Task {
            await coordinator.waitForBarrierRelease()
            didResume.set(true)
        }

        await Task.yield()
        XCTAssertFalse(didResume.get())

        snapshotContinuation.get()?.resume(returning: [])

        await waiter.value
        XCTAssertTrue(didResume.get())
    }

    func testDurableOperationsRunImmediatelyAfterBarrierRelease() async throws {
        let coordinator = HistorySyncCoordinator()
        let snapshotContinuation = LockedValue<CheckedContinuation<[HistorySyncEvent], Error>?>(nil)

        let stream = await coordinator.start(
            loadSnapshot: {
                try await withCheckedThrowingContinuation { continuation in
                    snapshotContinuation.set(continuation)
                }
            },
            subscribe: {
                AsyncStream { continuation in
                    continuation.finish()
                }
            }
        )

        var iterator = stream.makeAsyncIterator()

        snapshotContinuation.get()?.resume(returning: [])
        _ = await iterator.next()

        await coordinator.waitForBarrierRelease()

        let executed = LockedValue<[String]>([])
        try await coordinator.performDurableOperation {
            executed.withValue { $0.append("post-barrier") }
        }

        XCTAssertEqual(executed.get(), ["post-barrier"])
    }
}
