import Foundation
import XCTest
@testable import Valdis

final class ServerBackedHistoryProviderTests: XCTestCase {
    func testEventsFinishWhenProviderDeinitializes() async {
        var provider: ServerBackedHistoryProvider? = ServerBackedHistoryProvider(
            storageClient: .testNoop,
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
            storageClient: .testNoop,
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
            storageClient: .testNoop,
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
            storageClient: .testNoop,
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

    func testHydrateRequestsSortedSnapshotAndPromotes() async throws {
        let recorder = PromotionRecorder()
        let hydrateRecorder = HydrateCursorRecorder()
        let (sessionStream, _) = AsyncStream.makeStream(
            of: ServerBackedSessionEvent.self,
            bufferingPolicy: .unbounded
        )

        let storageClient = makeStorageDependency { temp, durable in
            await recorder.record(temp: temp, durable: durable)
            return MessagePromotionResult(
                promotedMessageIDs: [durable.id],
                cursor: MessagePromotionCursor(
                    lastSyncTimestamp: durable.updatedAt,
                    lastMessageID: durable.id
                ),
                didAdvanceCursor: true
            )
        }

        let firstUpdatedAt = Date(timeIntervalSince1970: 1_700_000_010)
        let secondUpdatedAt = Date(timeIntervalSince1970: 1_700_000_020)
        let conversationID = UUID()
        let firstMessageID = UUID(uuidString: "00000000-0000-0000-0000-00000000000A")!
        let secondMessageID = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!

        let firstMessage = ServerBackedLLMMessageCreatedEvent(
            conversationID: conversationID,
            messageID: firstMessageID,
            seq: 1,
            role: .assistant,
            text: "first",
            createdAt: firstUpdatedAt,
            updatedAt: firstUpdatedAt,
            isDeleted: false
        )

        let secondMessage = ServerBackedLLMMessageCreatedEvent(
            conversationID: conversationID,
            messageID: secondMessageID,
            seq: 2,
            role: .assistant,
            text: "second",
            createdAt: secondUpdatedAt,
            updatedAt: secondUpdatedAt,
            isDeleted: false
        )

        let provider = ServerBackedHistoryProvider(
            storageClient: storageClient,
            hydrate: { cursor in
                await hydrateRecorder.record(cursor)
                return [
                    .llm(.messageCreated(secondMessage)),
                    .llm(.messageCreated(firstMessage))
                ]
            },
            sessionEvents: { sessionStream }
        )

        let initialCursor = HistorySyncCursor(
            lastUpdatedAt: Date(timeIntervalSince1970: 1_700_000_000),
            lastMessageID: UUID()
        )

        let events = try await provider.hydrate(since: initialCursor)

        let recordedCursor = await hydrateRecorder.values()
        XCTAssertEqual(recordedCursor, [initialCursor])

        let promotions = await recorder.values()
        XCTAssertEqual(promotions.count, 2)
        XCTAssertEqual(promotions[0].1.id, firstMessageID)
        XCTAssertEqual(promotions[1].1.id, secondMessageID)

        let expectedFirstCursor = HistorySyncCursor(
            lastUpdatedAt: firstUpdatedAt,
            lastMessageID: firstMessageID
        )
        let expectedSecondCursor = HistorySyncCursor(
            lastUpdatedAt: secondUpdatedAt,
            lastMessageID: secondMessageID
        )

        let expectedEvents: [HistorySyncEvent] = [
            .mutation(
                .promoteMessage(
                    temp: TempMessageSnapshot(
                        id: firstMessageID,
                        conversationId: conversationID,
                        role: .assistant,
                        text: "first",
                        createdAt: firstUpdatedAt,
                        updatedAt: firstUpdatedAt,
                        isAcknowledged: true
                    ),
                    durable: MessageSnapshot(
                        id: firstMessageID,
                        conversationId: conversationID,
                        seq: 1,
                        isDeleted: false,
                        role: .assistant,
                        text: "first",
                        createdAt: firstUpdatedAt,
                        updatedAt: firstUpdatedAt
                    )
                )
            ),
            .cursorAdvanced(expectedFirstCursor),
            .mutation(
                .promoteMessage(
                    temp: TempMessageSnapshot(
                        id: secondMessageID,
                        conversationId: conversationID,
                        role: .assistant,
                        text: "second",
                        createdAt: secondUpdatedAt,
                        updatedAt: secondUpdatedAt,
                        isAcknowledged: true
                    ),
                    durable: MessageSnapshot(
                        id: secondMessageID,
                        conversationId: conversationID,
                        seq: 2,
                        isDeleted: false,
                        role: .assistant,
                        text: "second",
                        createdAt: secondUpdatedAt,
                        updatedAt: secondUpdatedAt
                    )
                )
            ),
            .cursorAdvanced(expectedSecondCursor)
        ]

        XCTAssertEqual(events, expectedEvents)
    }

    func testMessageCreatedPromotesTempAndAdvancesCursor() async throws {
        let recorder = PromotionRecorder()
        let (sessionStream, continuation) = AsyncStream.makeStream(
            of: ServerBackedSessionEvent.self,
            bufferingPolicy: .unbounded
        )

        let storageClient = makeStorageDependency { temp, durable in
            await recorder.record(temp: temp, durable: durable)
            return MessagePromotionResult(
                promotedMessageIDs: [durable.id],
                cursor: MessagePromotionCursor(
                    lastSyncTimestamp: durable.updatedAt,
                    lastMessageID: durable.id
                ),
                didAdvanceCursor: true
            )
        }

        let provider = ServerBackedHistoryProvider(
            storageClient: storageClient,
            sessionEvents: { sessionStream }
        )

        let hydrateEvents = try await provider.hydrate(since: HistorySyncCursor())
        XCTAssertTrue(hydrateEvents.isEmpty)

        let stream = await provider.events()
        var iterator = stream.makeAsyncIterator()

        let createdAt = Date(timeIntervalSince1970: 1_000)
        let updatedAt = Date(timeIntervalSince1970: 2_000)
        let conversationID = UUID()
        let messageID = UUID()

        let message = ServerBackedLLMMessageCreatedEvent(
            conversationID: conversationID,
            messageID: messageID,
            seq: 1,
            role: .assistant,
            text: "hello",
            createdAt: createdAt,
            updatedAt: updatedAt,
            isDeleted: false
        )

        continuation.yield(.message(.llm(.messageCreated(message))))
        continuation.finish()

        var received: [HistorySyncEvent] = []
        while let event = await iterator.next() {
            received.append(event)
        }

        let promotions = await recorder.values()
        XCTAssertEqual(promotions.count, 1)

        let expectedTemp = TempMessageSnapshot(
            id: messageID,
            conversationId: conversationID,
            role: .assistant,
            text: "hello",
            createdAt: createdAt,
            updatedAt: updatedAt,
            isAcknowledged: true
        )

        let expectedDurable = MessageSnapshot(
            id: messageID,
            conversationId: conversationID,
            seq: 1,
            isDeleted: false,
            role: .assistant,
            text: "hello",
            createdAt: createdAt,
            updatedAt: updatedAt
        )

        XCTAssertEqual(promotions.first?.0, expectedTemp)
        XCTAssertEqual(promotions.first?.1, expectedDurable)

        let expectedCursor = HistorySyncCursor(lastUpdatedAt: updatedAt, lastMessageID: messageID)
        XCTAssertEqual(
            received,
            [
                .mutation(.promoteMessage(temp: expectedTemp, durable: expectedDurable)),
                .cursorAdvanced(expectedCursor)
            ]
        )
    }

    func testDuplicateMessageCreatedIsDropped() async throws {
        let recorder = PromotionRecorder()
        let (sessionStream, continuation) = AsyncStream.makeStream(
            of: ServerBackedSessionEvent.self,
            bufferingPolicy: .unbounded
        )

        let storageClient = makeStorageDependency { temp, durable in
            await recorder.record(temp: temp, durable: durable)
            return MessagePromotionResult(
                promotedMessageIDs: [durable.id],
                cursor: MessagePromotionCursor(
                    lastSyncTimestamp: durable.updatedAt,
                    lastMessageID: durable.id
                ),
                didAdvanceCursor: true
            )
        }

        let provider = ServerBackedHistoryProvider(
            storageClient: storageClient,
            sessionEvents: { sessionStream }
        )

        _ = try await provider.hydrate(since: HistorySyncCursor())

        let stream = await provider.events()
        var iterator = stream.makeAsyncIterator()

        let timestamp = Date(timeIntervalSince1970: 5_000)
        let conversationID = UUID()
        let messageID = UUID()

        let message = ServerBackedLLMMessageCreatedEvent(
            conversationID: conversationID,
            messageID: messageID,
            seq: 1,
            role: .assistant,
            text: "hello",
            createdAt: timestamp,
            updatedAt: timestamp,
            isDeleted: false
        )

        continuation.yield(.message(.llm(.messageCreated(message))))

        _ = await iterator.next()
        _ = await iterator.next()

        continuation.yield(.message(.llm(.messageCreated(message))))
        await Task.yield()
        continuation.finish()

        var remainder: [HistorySyncEvent] = []
        while let event = await iterator.next() {
            remainder.append(event)
        }

        let promotions = await recorder.values()
        XCTAssertEqual(promotions.count, 1)
        XCTAssertTrue(remainder.isEmpty)
    }

    func testLexicographicOrderingAdvancesCursor() async throws {
        let recorder = PromotionRecorder()
        let (sessionStream, continuation) = AsyncStream.makeStream(
            of: ServerBackedSessionEvent.self,
            bufferingPolicy: .unbounded
        )

        let storageClient = makeStorageDependency { temp, durable in
            await recorder.record(temp: temp, durable: durable)
            return MessagePromotionResult(
                promotedMessageIDs: [durable.id],
                cursor: MessagePromotionCursor(
                    lastSyncTimestamp: durable.updatedAt,
                    lastMessageID: durable.id
                ),
                didAdvanceCursor: true
            )
        }

        let provider = ServerBackedHistoryProvider(
            storageClient: storageClient,
            sessionEvents: { sessionStream }
        )

        _ = try await provider.hydrate(since: HistorySyncCursor())

        let stream = await provider.events()
        var iterator = stream.makeAsyncIterator()

        let conversationID = UUID()
        let baseDate = Date(timeIntervalSince1970: 10_000)
        let idA = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
        let idB = UUID(uuidString: "00000000-0000-0000-0000-00000000000F")!
        let idC = UUID(uuidString: "00000000-0000-0000-0000-000000000000")!

        let eventA = ServerBackedLLMMessageCreatedEvent(
            conversationID: conversationID,
            messageID: idA,
            seq: 1,
            role: .assistant,
            text: "first",
            createdAt: baseDate,
            updatedAt: baseDate,
            isDeleted: false
        )

        continuation.yield(.message(.llm(.messageCreated(eventA))))
        let firstMutation = await iterator.next()
        let firstCursor = await iterator.next()

        let eventB = ServerBackedLLMMessageCreatedEvent(
            conversationID: conversationID,
            messageID: idB,
            seq: 2,
            role: .assistant,
            text: "second",
            createdAt: baseDate,
            updatedAt: baseDate,
            isDeleted: false
        )

        continuation.yield(.message(.llm(.messageCreated(eventB))))
        let secondMutation = await iterator.next()
        let secondCursor = await iterator.next()

        let older = ServerBackedLLMMessageCreatedEvent(
            conversationID: conversationID,
            messageID: idC,
            seq: 3,
            role: .assistant,
            text: "ignored",
            createdAt: Date(timeIntervalSince1970: 9_000),
            updatedAt: Date(timeIntervalSince1970: 9_000),
            isDeleted: false
        )

        continuation.yield(.message(.llm(.messageCreated(older))))
        await Task.yield()
        continuation.finish()

        var remainder: [HistorySyncEvent] = []
        while let event = await iterator.next() {
            remainder.append(event)
        }

        let promotions = await recorder.values()
        XCTAssertEqual(promotions.count, 2)

        let expectedTempA = TempMessageSnapshot(
            id: idA,
            conversationId: conversationID,
            role: .assistant,
            text: "first",
            createdAt: baseDate,
            updatedAt: baseDate,
            isAcknowledged: true
        )
        let expectedDurableA = MessageSnapshot(
            id: idA,
            conversationId: conversationID,
            seq: 1,
            isDeleted: false,
            role: .assistant,
            text: "first",
            createdAt: baseDate,
            updatedAt: baseDate
        )

        let expectedTempB = TempMessageSnapshot(
            id: idB,
            conversationId: conversationID,
            role: .assistant,
            text: "second",
            createdAt: baseDate,
            updatedAt: baseDate,
            isAcknowledged: true
        )
        let expectedDurableB = MessageSnapshot(
            id: idB,
            conversationId: conversationID,
            seq: 2,
            isDeleted: false,
            role: .assistant,
            text: "second",
            createdAt: baseDate,
            updatedAt: baseDate
        )

        XCTAssertEqual(promotions[0].0, expectedTempA)
        XCTAssertEqual(promotions[0].1, expectedDurableA)
        XCTAssertEqual(promotions[1].0, expectedTempB)
        XCTAssertEqual(promotions[1].1, expectedDurableB)

        XCTAssertEqual(
            [firstMutation, firstCursor, secondMutation, secondCursor].compactMap { $0 },
            [
                .mutation(.promoteMessage(temp: expectedTempA, durable: expectedDurableA)),
                .cursorAdvanced(HistorySyncCursor(lastUpdatedAt: baseDate, lastMessageID: idA)),
                .mutation(.promoteMessage(temp: expectedTempB, durable: expectedDurableB)),
                .cursorAdvanced(HistorySyncCursor(lastUpdatedAt: baseDate, lastMessageID: idB))
            ]
        )
        XCTAssertTrue(remainder.isEmpty)
    }

    func testMessageCreatedWithLowerIdentifierThanCursorIsDropped() async throws {
        let recorder = PromotionRecorder()
        let (sessionStream, continuation) = AsyncStream.makeStream(
            of: ServerBackedSessionEvent.self,
            bufferingPolicy: .unbounded
        )

        let storageClient = makeStorageDependency { temp, durable in
            await recorder.record(temp: temp, durable: durable)
            return MessagePromotionResult(
                promotedMessageIDs: [durable.id],
                cursor: MessagePromotionCursor(
                    lastSyncTimestamp: durable.updatedAt,
                    lastMessageID: durable.id
                ),
                didAdvanceCursor: true
            )
        }

        let provider = ServerBackedHistoryProvider(
            storageClient: storageClient,
            sessionEvents: { sessionStream }
        )

        _ = try await provider.hydrate(since: HistorySyncCursor())

        let stream = await provider.events()
        var iterator = stream.makeAsyncIterator()

        let conversationID = UUID()
        let baseDate = Date(timeIntervalSince1970: 12_000)
        let higherIdentifier = UUID(uuidString: "00000000-0000-0000-0000-00000000000f")!
        let lowerIdentifier = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!

        let higherEvent = ServerBackedLLMMessageCreatedEvent(
            conversationID: conversationID,
            messageID: higherIdentifier,
            seq: 1,
            role: .assistant,
            text: "higher",
            createdAt: baseDate,
            updatedAt: baseDate,
            isDeleted: false
        )

        continuation.yield(.message(.llm(.messageCreated(higherEvent))))

        let firstMutation = await iterator.next()
        let firstCursor = await iterator.next()

        let lowerEvent = ServerBackedLLMMessageCreatedEvent(
            conversationID: conversationID,
            messageID: lowerIdentifier,
            seq: 2,
            role: .assistant,
            text: "lower",
            createdAt: baseDate,
            updatedAt: baseDate,
            isDeleted: false
        )

        continuation.yield(.message(.llm(.messageCreated(lowerEvent))))
        await Task.yield()
        continuation.finish()

        var remainder: [HistorySyncEvent] = []
        while let event = await iterator.next() {
            remainder.append(event)
        }

        let promotions = await recorder.values()
        XCTAssertEqual(promotions.count, 1)

        let expectedTemp = TempMessageSnapshot(
            id: higherIdentifier,
            conversationId: conversationID,
            role: .assistant,
            text: "higher",
            createdAt: baseDate,
            updatedAt: baseDate,
            isAcknowledged: true
        )

        let expectedDurable = MessageSnapshot(
            id: higherIdentifier,
            conversationId: conversationID,
            seq: 1,
            isDeleted: false,
            role: .assistant,
            text: "higher",
            createdAt: baseDate,
            updatedAt: baseDate
        )

        XCTAssertEqual(promotions.first?.0, expectedTemp)
        XCTAssertEqual(promotions.first?.1, expectedDurable)

        XCTAssertEqual(
            [firstMutation, firstCursor].compactMap { $0 },
            [
                .mutation(.promoteMessage(temp: expectedTemp, durable: expectedDurable)),
                .cursorAdvanced(HistorySyncCursor(lastUpdatedAt: baseDate, lastMessageID: higherIdentifier))
            ]
        )

        XCTAssertTrue(remainder.isEmpty)
    }

    func testDeleteMessageSoftDeletesAndAdvancesCursor() async throws {
        let recorder = PromotionRecorder()
        let (sessionStream, continuation) = AsyncStream.makeStream(
            of: ServerBackedSessionEvent.self,
            bufferingPolicy: .unbounded
        )

        let storageClient = makeStorageDependency { temp, durable in
            await recorder.record(temp: temp, durable: durable)
            return MessagePromotionResult(
                promotedMessageIDs: [durable.id],
                cursor: MessagePromotionCursor(
                    lastSyncTimestamp: durable.updatedAt,
                    lastMessageID: durable.id
                ),
                didAdvanceCursor: true
            )
        }

        let provider = ServerBackedHistoryProvider(
            storageClient: storageClient,
            sessionEvents: { sessionStream }
        )

        _ = try await provider.hydrate(since: HistorySyncCursor())

        let stream = await provider.events()
        var iterator = stream.makeAsyncIterator()

        let updatedAt = Date(timeIntervalSince1970: 7_000)
        let conversationID = UUID()
        let messageID = UUID()

        let deletion = ServerBackedLLMMessageCreatedEvent(
            conversationID: conversationID,
            messageID: messageID,
            seq: 1,
            role: .assistant,
            text: "",
            createdAt: updatedAt,
            updatedAt: updatedAt,
            isDeleted: true
        )

        continuation.yield(.message(.llm(.messageCreated(deletion))))
        continuation.finish()

        var received: [HistorySyncEvent] = []
        while let event = await iterator.next() {
            received.append(event)
        }

        let promotions = await recorder.values()
        XCTAssertEqual(promotions.count, 1)

        let durable = MessageSnapshot(
            id: messageID,
            conversationId: conversationID,
            seq: 1,
            isDeleted: true,
            role: .assistant,
            text: "",
            createdAt: updatedAt,
            updatedAt: updatedAt
        )

        XCTAssertEqual(promotions.first?.1, durable)

        let cursor = HistorySyncCursor(lastUpdatedAt: updatedAt, lastMessageID: messageID)
        XCTAssertEqual(
            received,
            [
                .mutation(.deleteMessage(messageID)),
                .cursorAdvanced(cursor)
            ]
        )
    }

    func testPromotionFailureEmitsFailure() async {
        enum StubError: Error { case failed }

        let (sessionStream, continuation) = AsyncStream.makeStream(
            of: ServerBackedSessionEvent.self,
            bufferingPolicy: .unbounded
        )

        let storageClient = makeStorageDependency { _, _ in
            throw StubError.failed
        }

        let provider = ServerBackedHistoryProvider(
            storageClient: storageClient,
            sessionEvents: { sessionStream }
        )

        _ = try? await provider.hydrate(since: HistorySyncCursor())

        let stream = await provider.events()
        var iterator = stream.makeAsyncIterator()

        let now = Date()
        let conversationID = UUID()
        let messageID = UUID()

        let message = ServerBackedLLMMessageCreatedEvent(
            conversationID: conversationID,
            messageID: messageID,
            seq: 1,
            role: .assistant,
            text: "failure",
            createdAt: now,
            updatedAt: now,
            isDeleted: false
        )

        continuation.yield(.message(.llm(.messageCreated(message))))
        continuation.finish()

        let first = await iterator.next()
        let second = await iterator.next()

        guard let firstEvent = first else {
            XCTFail("Expected failure event")
            return
        }

        guard case .failure = firstEvent else {
            XCTFail("Expected failure event")
            return
        }

        XCTAssertNil(second)
    }
}

private actor PromotionRecorder {
    private var recorded: [(TempMessageSnapshot, MessageSnapshot)] = []

    func record(temp: TempMessageSnapshot, durable: MessageSnapshot) {
        recorded.append((temp, durable))
    }

    func values() -> [(TempMessageSnapshot, MessageSnapshot)] {
        recorded
    }
}

private actor HydrateCursorRecorder {
    private var recorded: [HistorySyncCursor] = []

    func record(_ cursor: HistorySyncCursor) {
        recorded.append(cursor)
    }

    func values() -> [HistorySyncCursor] {
        recorded
    }
}

private func makeStorageDependency(
    promote: @escaping @Sendable (TempMessageSnapshot, MessageSnapshot) async throws -> MessagePromotionResult
) -> StorageClient {
    StorageClient(
        selections: .init(apply: { _ in }),
        providerInstances: .init(
            list: { _ in [] },
            edit: { _ in nil },
            snapshot: { _ in nil },
            kind: { _ in nil }
        ),
        installables: .init(
            edit: { _ in },
            delete: { _ in false },
            localURL: { _, _, _ in nil }
        ),
        conversations: .unimplemented,
        tempHistory: .init(
            createConversation: { _ in },
            createMessage: { _ in },
            promoteConversation: { _, _ in },
            promoteMessage: promote,
            deleteConversation: { _ in },
            deleteMessage: { _ in }
        )
    )
}
