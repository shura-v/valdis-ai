import Foundation
import XCTest
@testable import Valdis

final class HistorySyncCoordinatorTests: XCTestCase {
    func testDurableOperationsDeferredUntilSnapshotCompletes() async throws {
        let barrierRaised = LockedValue<Int>(0)
        let barrierReleased = LockedValue<Int>(0)
        let metrics = HistorySyncCoordinator.Metrics(
            recordBarrierRaised: {
                barrierRaised.withValue { $0 += 1 }
            },
            recordBarrierReleased: {
                barrierReleased.withValue { $0 += 1 }
            }
        )

        let coordinator = HistorySyncCoordinator(metrics: metrics)

        let snapshotContinuation = LockedValue<CheckedContinuation<[HistorySyncEvent], Error>?>(nil)
        let liveStreamContinuation = LockedValue<AsyncStream<HistorySyncEvent>.Continuation?>(nil)

        let stream = await coordinator.start(
            loadSnapshot: {
                try await withCheckedThrowingContinuation { continuation in
                    snapshotContinuation.set(continuation)
                }
            },
            subscribe: {
                AsyncStream { continuation in
                    liveStreamContinuation.set(continuation)
                }
            }
        )

        var iterator = stream.makeAsyncIterator()
        let executed = LockedValue<[String]>([])

        let durableTask = Task {
            try await coordinator.performDurableOperation {
                executed.withValue { $0.append("first") }
            }
        }

        await Task.yield()
        XCTAssertEqual(executed.get(), [])

        snapshotContinuation.get()?.resume(returning: [])
        liveStreamContinuation.get()?.finish()

        let completion = await iterator.next()
        XCTAssertNil(completion)

        try await durableTask.value
        XCTAssertEqual(executed.get(), ["first"])
        XCTAssertEqual(barrierRaised.get(), 1)
        XCTAssertEqual(barrierReleased.get(), 1)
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

    func testSnapshotEventsAreBatchedIntoSingleStreamEmission() async {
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

        let tempSnapshot = TempMessageSnapshot(
            id: UUID(),
            conversationId: UUID(),
            role: .assistant,
            text: "batched",
            createdAt: Date(timeIntervalSince1970: 100),
            updatedAt: Date(timeIntervalSince1970: 200),
            isAcknowledged: true
        )

        let durableSnapshot = MessageSnapshot(
            id: tempSnapshot.id,
            conversationId: tempSnapshot.conversationId,
            seq: 1,
            isDeleted: false,
            role: .assistant,
            text: "batched",
            createdAt: tempSnapshot.createdAt,
            updatedAt: tempSnapshot.updatedAt
        )

        let cursor = HistorySyncCursor(
            lastUpdatedAt: tempSnapshot.updatedAt,
            lastMessageID: tempSnapshot.id
        )

        let snapshotEvents: [HistorySyncEvent] = [
            .mutation(.promoteMessage(temp: tempSnapshot, durable: durableSnapshot)),
            .cursorAdvanced(cursor)
        ]

        snapshotContinuation.get()?.resume(returning: snapshotEvents)

        let firstEvent = await iterator.next()
        XCTAssertEqual(firstEvent, .snapshotBatch(snapshotEvents))
        let completion = await iterator.next()
        XCTAssertNil(completion)
    }
}
