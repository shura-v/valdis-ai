import Foundation
import XCTest
@testable import Valdis

final class HistorySyncRequestDispatcherTests: XCTestCase {
    func testSyncEmitsRequestAndReturnsResponse() async throws {
        let expectedConversationID = UUID()
        let expectedRequestID = UUID(uuidString: "10000000-0000-0000-0000-000000000000")!
        let expectedCursor = HistorySyncCursor(
            lastUpdatedAt: Date(timeIntervalSince1970: 1_700_000_000),
            lastMessageID: UUID(uuidString: "20000000-0000-0000-0000-000000000000")!
        )
        let expectedConversation = ConversationSnapshot(
            id: expectedConversationID,
            title: "Demo",
            createdAt: Date(timeIntervalSince1970: 1_600_000_000),
            lastActivityAt: Date(timeIntervalSince1970: 1_650_000_000),
            state: .idle
        )

        let requestBox = LockedBox<HistorySyncRequestEvent?>(nil)
        let acknowledgementBox = LockedBox<[UUID]?>(nil)
        let pendingMessages = [
            TempMessageSnapshot(
                id: UUID(uuidString: "30000000-0000-0000-0000-000000000000")!,
                conversationId: expectedConversationID,
                role: .user,
                text: "Hello",
                createdAt: Date(timeIntervalSince1970: 1_700_000_010),
                updatedAt: Date(timeIntervalSince1970: 1_700_000_010)
            ),
            TempMessageSnapshot(
                id: UUID(uuidString: "40000000-0000-0000-0000-000000000000")!,
                conversationId: expectedConversationID,
                role: .assistant,
                text: "World",
                createdAt: Date(timeIntervalSince1970: 1_700_000_020),
                updatedAt: Date(timeIntervalSince1970: 1_700_000_025)
            )
        ]

        let realtime = ChatRealtimeClient(
            connectionState: { .connected },
            connect: { _ in },
            disconnect: {},
            send: { _ in },
            events: {
                AsyncStream { continuation in
                    continuation.finish()
                }
            },
            opened: {
                AsyncStream { continuation in
                    continuation.finish()
                }
            },
            closed: {
                AsyncStream { continuation in
                    continuation.finish()
                }
            },
            waitUntilConnected: { _ in true },
            emitWithAck: { request, _, match, _ in
                guard let request = request as? HistorySyncRequestEvent else {
                    XCTFail("Unexpected request type: \(request)")
                    throw XCTSkip("invalid request")
                }
                requestBox.set(request)

                let response = HistorySyncResponseEvent(
                    request_id: request.request_id,
                    conversation_id: request.conversation_id,
                    cursor: HistorySyncCursor(
                        lastUpdatedAt: Date(timeIntervalSince1970: 1_700_000_100),
                        lastMessageID: UUID(uuidString: "30000000-0000-0000-0000-000000000000")!
                    ),
                    messages: []
                )

                XCTAssertTrue(match(response))
                return response
            }
        )

        let dispatcher = HistorySyncRequestDispatcher.live(
            realtime: realtime,
            conversations: .stub(snapshot: expectedConversation),
            tempHistory: .stub(
                pending: pendingMessages,
                onAcknowledge: { acknowledgementBox.set($0) }
            ),
            sessionPolicy: SessionPolicy(requestTimeout: .seconds(5)),
            uuid: IdGenerator { expectedRequestID }
        )

        let response = try await dispatcher.sync(
            descriptor: ProviderDescriptor(id: UUID(), kind: .serverBacked),
            conversationID: expectedConversationID,
            cursor: expectedCursor
        )

        let capturedRequest = requestBox.get()
        XCTAssertEqual(response.request_id, expectedRequestID)
        XCTAssertEqual(response.conversation_id, expectedConversationID)
        XCTAssertEqual(capturedRequest?.request_id, expectedRequestID)
        XCTAssertEqual(capturedRequest?.conversation_id, expectedConversationID)
        XCTAssertEqual(capturedRequest?.cursor, expectedCursor)
        XCTAssertEqual(capturedRequest?.conversation, expectedConversation)
        XCTAssertEqual(
            capturedRequest?.messages,
            pendingMessages.map(MessageSnapshot.init(temp:))
        )
        let acknowledged = try XCTUnwrap(acknowledgementBox.get())
        XCTAssertEqual(acknowledged, pendingMessages.map(\.id))
    }

    func testSyncThrowsWhenConnectionUnavailable() async {
        let realtime = ChatRealtimeClient(
            connectionState: { .disconnected },
            connect: { _ in },
            disconnect: {},
            send: { _ in },
            events: {
                AsyncStream { continuation in
                    continuation.finish()
                }
            },
            opened: {
                AsyncStream { continuation in
                    continuation.finish()
                }
            },
            closed: {
                AsyncStream { continuation in
                    continuation.finish()
                }
            },
            waitUntilConnected: { _ in false },
            emitWithAck: { _, _, _, _ in
                XCTFail("emitWithAck should not be called when connection is unavailable")
                throw XCTSkip("unexpected call")
            }
        )

        let dispatcher = HistorySyncRequestDispatcher.live(
            realtime: realtime,
            conversations: .stub(snapshot: nil),
            tempHistory: .stub(pending: [], onAcknowledge: { _ in }),
            sessionPolicy: SessionPolicy(requestTimeout: .seconds(2)),
            uuid: .live
        )

        await XCTAssertThrowsErrorAsync(
            try await dispatcher.sync(
                descriptor: ProviderDescriptor(id: UUID(), kind: .serverBacked),
                conversationID: UUID(),
                cursor: HistorySyncCursor()
            )
        ) { error in
            guard case HistorySyncRequestDispatcher.Error.connectionUnavailable = error else {
                XCTFail("Unexpected error: \(error)")
                return
            }
        }
    }

    func testWaitUntilSyncFinishedSuspendsUntilResponse() async throws {
        let conversationID = UUID()
        let requestID = UUID(uuidString: "50000000-0000-0000-0000-000000000000")!
        let responseCursor = HistorySyncCursor(
            lastUpdatedAt: Date(timeIntervalSince1970: 1_800_000_000),
            lastMessageID: UUID(uuidString: "60000000-0000-0000-0000-000000000000")!
        )

        let requestBox = LockedBox<HistorySyncRequestEvent?>(nil)
        let continuationBox = LockedBox<CheckedContinuation<Void, Never>?>(nil)
        let realtime = ChatRealtimeClient(
            connectionState: { .connected },
            connect: { _ in },
            disconnect: {},
            send: { _ in },
            events: {
                AsyncStream { continuation in
                    continuation.finish()
                }
            },
            opened: {
                AsyncStream { continuation in
                    continuation.finish()
                }
            },
            closed: {
                AsyncStream { continuation in
                    continuation.finish()
                }
            },
            waitUntilConnected: { _ in true },
            emitWithAck: { request, _, matcher, _ in
                guard let event = request as? HistorySyncRequestEvent else {
                    XCTFail("Unexpected request type")
                    throw XCTSkip("invalid request")
                }
                requestBox.set(event)

                await withCheckedContinuation { continuation in
                    continuationBox.set(continuation)
                }

                let response = HistorySyncResponseEvent(
                    request_id: event.request_id,
                    conversation_id: event.conversation_id,
                    cursor: responseCursor,
                    messages: []
                )

                XCTAssertTrue(matcher(response))
                return response
            }
        )

        let dispatcher = HistorySyncRequestDispatcher.live(
            realtime: realtime,
            conversations: .stub(snapshot: nil),
            tempHistory: .stub(pending: [], onAcknowledge: { _ in }),
            sessionPolicy: SessionPolicy(requestTimeout: .seconds(5)),
            uuid: IdGenerator { requestID }
        )

        let syncTask = Task {
            try await dispatcher.sync(
                descriptor: ProviderDescriptor(id: UUID(), kind: .serverBacked),
                conversationID: conversationID,
                cursor: HistorySyncCursor()
            )
        }

        // Wait for the dispatcher to start the sync and block inside emitWithAck
        while requestBox.get() == nil || continuationBox.get() == nil {
            try await Task.sleep(nanoseconds: 1_000_000)
        }

        let waiterFinished = LockedBox(false)
        let waiterTask = Task {
            await dispatcher.waitUntilSyncFinished(for: conversationID)
            waiterFinished.set(true)
        }

        // Give the waiter a chance to suspend
        try await Task.sleep(nanoseconds: 5_000_000)
        XCTAssertFalse(waiterFinished.get())

        continuationBox.get()?.resume()

        let _ = try await syncTask.value
        await waiterTask.value

        XCTAssertTrue(waiterFinished.get())
    }
}

private extension StorageConversationsClient {
    static func stub(snapshot: ConversationSnapshot?) -> StorageConversationsClient {
        StorageConversationsClient(
            importConversation: { _ in },
            importConversations: { _ in },
            create: { _, _, _ in UUID() },
            createWithId: { _, _, _, _ in },
            upsert: { _ in },
            rename: { _, _ in nil },
            delete: { _ in nil },
            markActivity: { _, _ in },
            updateState: { _, _ in },
            setDeletionState: { _, _ in },
            deletionState: { _ in nil },
            snapshot: { _ in snapshot },
            listOrderedByActivity: { [] }
        )
    }
}

private extension StorageTempHistoryClient {
    static func stub(
        pending: [TempMessageSnapshot],
        onAcknowledge: @escaping @Sendable ([UUID]) -> Void
    ) -> StorageTempHistoryClient {
        StorageTempHistoryClient(
            createConversation: { _ in },
            createMessage: { _ in },
            promoteConversation: { _, _ in },
            promoteMessage: { _, _ in
                MessagePromotionResult(
                    promotedMessageIDs: [],
                    cursor: MessagePromotionCursor(),
                    didAdvanceCursor: false
                )
            },
            hasPendingMessages: { _ in false },
            pendingMessages: { _ in pending },
            markMessagesAcknowledged: { ids in onAcknowledge(ids) },
            deleteConversation: { _ in },
            deleteMessage: { _ in }
        )
    }
}

private func XCTAssertThrowsErrorAsync<T>(_ expression: @autoclosure () async throws -> T, _ errorHandler: (Swift.Error) -> Void = { _ in }) async {
    do {
        _ = try await expression()
        XCTFail("Expected expression to throw, but it completed successfully")
    } catch {
        errorHandler(error)
    }
}

private final class LockedBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: Value

    init(_ value: Value) {
        storage = value
    }

    func set(_ value: Value) {
        lock.lock()
        storage = value
        lock.unlock()
    }

    func get() -> Value {
        lock.lock()
        let current = storage
        lock.unlock()
        return current
    }
}
