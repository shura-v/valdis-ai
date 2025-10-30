import Foundation
import XCTest
@testable import Valdis

final class HistorySyncCoordinatorLiveEventsTests: XCTestCase {
    func testLiveEventAcknowledgedDuringBarrierPromotesAfterRelease() async throws {
        let messageID = UUID()
        let conversationID = UUID()
        let createdAt = Date(timeIntervalSince1970: 1_000)
        let updatedAt = Date(timeIntervalSince1970: 2_000)
        let snapshotCompletedAt = Date(timeIntervalSince1970: 3_000)

        let tempRepository = TempMessagesRepositorySpy(responses: [messageID: true])
        let messagesRepository = MessagesRepositorySpy()

        let coordinator = HistorySyncCoordinator(
            metrics: .noop,
            tempMessagesRepository: tempRepository,
            messagesRepository: messagesRepository,
            now: { snapshotCompletedAt }
        )

        let snapshotContinuation = LockedValue<CheckedContinuation<[HistorySyncEvent], Error>?>(nil)
        let liveContinuation = LockedValue<AsyncStream<HistorySyncEvent>.Continuation?>(nil)

        let stream = await coordinator.start(
            loadSnapshot: {
                try await withCheckedThrowingContinuation { continuation in
                    snapshotContinuation.set(continuation)
                }
            },
            subscribe: {
                AsyncStream { continuation in
                    liveContinuation.set(continuation)
                }
            }
        )

        var iterator = stream.makeAsyncIterator()

        let tempSnapshot = TempMessageSnapshot(
            id: messageID,
            conversationId: conversationID,
            role: .assistant,
            text: "hello",
            createdAt: createdAt,
            updatedAt: updatedAt,
            isAcknowledged: true
        )

        let durableSnapshot = MessageSnapshot(
            id: messageID,
            conversationId: conversationID,
            seq: 1,
            isDeleted: false,
            role: .assistant,
            text: "hello",
            createdAt: createdAt,
            updatedAt: updatedAt
        )

        let event = HistorySyncEvent.mutation(
            .promoteMessage(temp: tempSnapshot, durable: durableSnapshot)
        )

        liveContinuation.get()?.yield(event)

        let receivedEvent = await iterator.next()
        XCTAssertEqual(receivedEvent, event)

        await Task.yield()

        let acknowledgedBeforeRelease = await tempRepository.acknowledgedSnapshots()
        let batchesBeforeRelease = await messagesRepository.recordedBatches()

        XCTAssertEqual(acknowledgedBeforeRelease.map(\.id), [messageID])
        XCTAssertTrue(batchesBeforeRelease.isEmpty)

        snapshotContinuation.get()?.resume(returning: [])
        await coordinator.waitForBarrierRelease()

        liveContinuation.get()?.finish()

        while let _ = await iterator.next() {}

        let batchesAfterRelease = await messagesRepository.recordedBatches()
        XCTAssertEqual(batchesAfterRelease.count, 1)
        XCTAssertEqual(batchesAfterRelease[0].records.map(\.temp.id), [messageID])
        XCTAssertEqual(batchesAfterRelease[0].snapshotCompletedAt, snapshotCompletedAt)

        await coordinator.stop()
    }

    func testLiveEventQueuedUntilAcknowledgementAvailable() async throws {
        let messageID = UUID()
        let conversationID = UUID()
        let createdAt = Date(timeIntervalSince1970: 4_000)
        let updatedAt = Date(timeIntervalSince1970: 5_000)
        let snapshotCompletedAt = Date(timeIntervalSince1970: 6_000)

        let tempRepository = TempMessagesRepositorySpy(responses: [messageID: false])
        let messagesRepository = MessagesRepositorySpy()

        let coordinator = HistorySyncCoordinator(
            metrics: .noop,
            tempMessagesRepository: tempRepository,
            messagesRepository: messagesRepository,
            now: { snapshotCompletedAt }
        )

        let snapshotContinuation = LockedValue<CheckedContinuation<[HistorySyncEvent], Error>?>(nil)
        let liveContinuation = LockedValue<AsyncStream<HistorySyncEvent>.Continuation?>(nil)

        let stream = await coordinator.start(
            loadSnapshot: {
                try await withCheckedThrowingContinuation { continuation in
                    snapshotContinuation.set(continuation)
                }
            },
            subscribe: {
                AsyncStream { continuation in
                    liveContinuation.set(continuation)
                }
            }
        )

        var iterator = stream.makeAsyncIterator()

        let tempSnapshot = TempMessageSnapshot(
            id: messageID,
            conversationId: conversationID,
            role: .assistant,
            text: "pending",
            createdAt: createdAt,
            updatedAt: updatedAt,
            isAcknowledged: true
        )

        let durableSnapshot = MessageSnapshot(
            id: messageID,
            conversationId: conversationID,
            seq: 1,
            isDeleted: false,
            role: .assistant,
            text: "pending",
            createdAt: createdAt,
            updatedAt: updatedAt
        )

        let event = HistorySyncEvent.mutation(
            .promoteMessage(temp: tempSnapshot, durable: durableSnapshot)
        )

        liveContinuation.get()?.yield(event)

        let firstEvent = await iterator.next()
        XCTAssertEqual(firstEvent, event)

        await Task.yield()

        let acknowledgedBeforeRelease = await tempRepository.acknowledgedSnapshots()
        XCTAssertEqual(acknowledgedBeforeRelease.count, 1)

        let batchesBeforeRelease = await messagesRepository.recordedBatches()
        XCTAssertTrue(batchesBeforeRelease.isEmpty)

        await tempRepository.setResponse(true, for: messageID)

        snapshotContinuation.get()?.resume(returning: [])
        await coordinator.waitForBarrierRelease()

        liveContinuation.get()?.finish()

        while let _ = await iterator.next() {}

        let batchesAfterRelease = await messagesRepository.recordedBatches()
        XCTAssertEqual(batchesAfterRelease.count, 1)
        XCTAssertEqual(batchesAfterRelease[0].records.map(\.temp.id), [messageID])

        let acknowledgedAfterRelease = await tempRepository.acknowledgedSnapshots()
        XCTAssertEqual(acknowledgedAfterRelease.count, 2)

        await coordinator.stop()
    }
}

private struct TempMessagesRepositorySpy: TempMessagesRepository {
    private actor Storage {
        var responses: [UUID: Bool]
        var acknowledged: [TempMessageSnapshot]

        init(responses: [UUID: Bool]) {
            self.responses = responses
            self.acknowledged = []
        }

        func recordBatch(snapshots: [TempMessageSnapshot]) -> Set<UUID> {
            var acked: Set<UUID> = []
            for snapshot in snapshots {
                acknowledged.append(snapshot)
                if responses[snapshot.id] == true {
                    acked.insert(snapshot.id)
                }
            }
            return acked
        }

        func update(response: Bool, for id: UUID) {
            responses[id] = response
        }

        func loadAcknowledged() -> [TempMessageSnapshot] {
            acknowledged
        }
    }

    private let storage: Storage

    init(responses: [UUID: Bool]) {
        storage = Storage(responses: responses)
    }

    // batch ACK, as expected by the coordinator
    func acknowledge(temps: [TempMessageSnapshot]) async throws -> Set<UUID> {
        await storage.recordBatch(snapshots: temps)
    }

    // helper to change response in tests
    func setResponse(_ value: Bool, for id: UUID) async {
        await storage.update(response: value, for: id)
    }

    // helper to inspect what was ACKed
    func acknowledgedSnapshots() async -> [TempMessageSnapshot] {
        await storage.loadAcknowledged()
    }
}

private struct MessagesRepositorySpy: MessagesRepository {
    private actor Storage {
        var batches: [TempPromotionBatch] = []

        func append(_ batch: TempPromotionBatch) {
            batches.append(batch)
        }

        func load() -> [TempPromotionBatch] {
            batches
        }
    }

    private let storage = Storage()

    func promote(tempBatch: TempPromotionBatch) async throws {
        await storage.append(tempBatch)
    }

    func recordedBatches() async -> [TempPromotionBatch] {
        await storage.load()
    }
}
