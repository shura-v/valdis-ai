import XCTest
import Logging
@testable import Valdis

final class ServerBackedWebSocketConnectionChunkingTests: XCTestCase {
    func testHistoryRequestChunkerSplitsMessages() throws {
        let chunker = ServerBackedRealtimeChunker(providerLimit: 1400)
        let conversationID = UUID(uuidString: "10000000-0000-0000-0000-000000000000")!
        let requestID = UUID(uuidString: "20000000-0000-0000-0000-000000000000")!
        let cursor = HistorySyncCursor(lastUpdatedAt: Date(timeIntervalSince1970: 1))
        let snapshot = ConversationSnapshot(
            id: conversationID,
            title: "Sample",
            createdAt: Date(timeIntervalSince1970: 0),
            lastActivityAt: Date(timeIntervalSince1970: 1),
            state: .idle
        )
        let largeText = String(repeating: "A", count: 512)
        let messages: [MessageSnapshot] = (0..<3).map { index in
            MessageSnapshot(
                id: UUID(uuidString: "30000000-0000-0000-0000-00000000000\(index)")!,
                conversationId: conversationID,
                seq: index,
                role: .user,
                text: "\(largeText)-\(index)",
                createdAt: Date(timeIntervalSince1970: Double(index)),
                updatedAt: Date(timeIntervalSince1970: Double(index))
            )
        }

        let request = HistorySyncRequestEvent(
            request_id: requestID,
            conversation_id: conversationID,
            cursor: cursor,
            messages: messages,
            conversation: snapshot
        )

        let chunks = try chunker.chunkHistoryRequest(request)
        XCTAssertGreaterThan(chunks.count, 1)
        XCTAssertEqual(chunks.first?.conversation?.id, conversationID)
        XCTAssertNil(chunks.dropFirst().first?.conversation)
        XCTAssertTrue(chunks.allSatisfy { $0.payload_limit_bytes == 1400 })
        XCTAssertEqual(chunks.reduce([]) { $0 + $1.messages }.count, messages.count)
        let envelopes = try chunks.map(RealtimeEventEnvelope.init)
        for envelope in envelopes {
            let payloadObject = try JSONSerialization.jsonObject(with: envelope.payload)
            let object: [String: Any] = [
                "type": envelope.type.rawValue,
                "payload": payloadObject
            ]
            let data = try JSONSerialization.data(withJSONObject: object)
            XCTAssertLessThanOrEqual(data.count, 1400)
        }
    }

    func testHistoryRequestChunkerFailsWhenSingleMessageTooLarge() throws {
        let chunker = ServerBackedRealtimeChunker(providerLimit: 256)
        let conversationID = UUID(uuidString: "11000000-0000-0000-0000-000000000000")!
        let requestID = UUID(uuidString: "21000000-0000-0000-0000-000000000000")!
        let cursor = HistorySyncCursor(lastUpdatedAt: Date(timeIntervalSince1970: 1))
        let snapshot = ConversationSnapshot(
            id: conversationID,
            title: "Sample",
            createdAt: Date(timeIntervalSince1970: 0),
            lastActivityAt: Date(timeIntervalSince1970: 1),
            state: .idle
        )
        let hugeText = String(repeating: "A", count: 8_192)
        let message = MessageSnapshot(
            id: UUID(uuidString: "31000000-0000-0000-0000-000000000000")!,
            conversationId: conversationID,
            seq: 0,
            role: .user,
            text: hugeText,
            createdAt: Date(timeIntervalSince1970: 0),
            updatedAt: Date(timeIntervalSince1970: 0)
        )
        let request = HistorySyncRequestEvent(
            request_id: requestID,
            conversation_id: conversationID,
            cursor: cursor,
            messages: [message],
            conversation: snapshot
        )

        XCTAssertThrowsError(try chunker.chunkHistoryRequest(request)) { error in
            guard case let HistorySyncRequestChunker.Error.messageExceedsLimit(messageID, _, limit) = error else {
                return XCTFail("Unexpected error \(error)")
            }
            XCTAssertEqual(messageID, message.id)
            XCTAssertEqual(limit, 256)
        }
    }

    func testConversationItemsCreateChunkerSplitsPayload() throws {
        let chunker = ServerBackedRealtimeChunker(providerLimit: 800)
        let conversationID = UUID(uuidString: "12000000-0000-0000-0000-000000000000")!
        let requestID = UUID(uuidString: "22000000-0000-0000-0000-000000000000")!
        let responseID = UUID(uuidString: "23000000-0000-0000-0000-000000000000")!
        let text = String(repeating: "A", count: 250)
        let items: [ConversationItemsCreateEvent.Item] = (0..<3).map { index in
            ConversationItemsCreateEvent.Item(
                text: "\(text)-\(index)",
                id: UUID(uuidString: "24000000-0000-0000-0000-00000000000\(index)")!
            )
        }

        let request = ConversationItemsCreateEvent(
            request_id: requestID,
            conversation_id: conversationID,
            items: items,
            create_response: .init(
                response_id: responseID,
                reply_to: nil,
                model: "gpt",
                params: nil
            )
        )

        let chunks = try chunker.chunkMessageCreate(request)
        XCTAssertGreaterThan(chunks.count, 1)
        XCTAssertTrue(chunks.dropLast().allSatisfy { $0.has_more })
        XCTAssertEqual(chunks.last?.has_more, false)
        XCTAssertTrue(chunks.dropLast().allSatisfy { $0.create_response == nil })
        XCTAssertEqual(chunks.last?.create_response?.response_id, responseID)
        XCTAssertEqual(chunks.reduce([]) { $0 + $1.items }.count, items.count)

        let envelopes = try chunks.map(RealtimeEventEnvelope.init)
        for envelope in envelopes {
            let payloadObject = try JSONSerialization.jsonObject(with: envelope.payload)
            let object: [String: Any] = [
                "type": envelope.type.rawValue,
                "payload": payloadObject
            ]
            let data = try JSONSerialization.data(withJSONObject: object)
            XCTAssertLessThanOrEqual(data.count, 800)
        }
    }

    func testConversationItemsCreateChunkerFailsWhenSingleItemTooLarge() throws {
        let chunker = ServerBackedRealtimeChunker(providerLimit: 256)
        let conversationID = UUID(uuidString: "13000000-0000-0000-0000-000000000000")!
        let requestID = UUID(uuidString: "23000000-0000-0000-0000-000000000000")!
        let hugeText = String(repeating: "A", count: 1_024)
        let request = ConversationItemsCreateEvent(
            request_id: requestID,
            conversation_id: conversationID,
            items: [
                .init(
                    text: hugeText,
                    id: UUID(uuidString: "24000000-0000-0000-0000-000000000000")!
                )
            ],
            create_response: .init(
                response_id: UUID(uuidString: "25000000-0000-0000-0000-000000000000")!,
                reply_to: nil,
                model: "gpt",
                params: nil
            )
        )

        XCTAssertThrowsError(try chunker.chunkMessageCreate(request)) { error in
            guard case let ConversationItemsCreateChunker.Error.itemExceedsLimit(itemID, _, limit) = error else {
                return XCTFail("Unexpected error \(error)")
            }
            XCTAssertEqual(itemID, request.items.first?.id)
            XCTAssertEqual(limit, 256)
        }
    }

    func testConversationItemsCreateChunkerFailsWhenEmptyPayloadStillTooLarge() throws {
        let chunker = ServerBackedRealtimeChunker(providerLimit: 1)
        let conversationID = UUID(uuidString: "14000000-0000-0000-0000-000000000000")!
        let requestID = UUID(uuidString: "24000000-0000-0000-0000-000000000000")!
        let responseID = UUID(uuidString: "25000000-0000-0000-0000-000000000000")!

        let request = ConversationItemsCreateEvent(
            request_id: requestID,
            conversation_id: conversationID,
            items: [],
            create_response: .init(
                response_id: responseID,
                reply_to: nil,
                model: "gpt",
                params: nil
            )
        )

        XCTAssertThrowsError(try chunker.chunkMessageCreate(request)) { error in
            guard case let ConversationItemsCreateChunker.Error.payloadExceedsLimit(payloadBytes, limit) = error else {
                return XCTFail("Unexpected error \(error)")
            }
            XCTAssertEqual(limit, 1)
            XCTAssertGreaterThan(payloadBytes, limit)
        }
    }

    func testConversationListRequestLimitInjection() throws {
        let chunker = ServerBackedRealtimeChunker(providerLimit: 1024)
        let requestID = UUID(uuidString: "40000000-0000-0000-0000-000000000000")!

        let request = ConversationListRequestEvent(request_id: requestID, payload_limit_bytes: 0)
        let updated = chunker.rewriteConversationListRequest(request)
        XCTAssertEqual(updated.payload_limit_bytes, 1024)

        let capped = ConversationListRequestEvent(request_id: requestID, payload_limit_bytes: 256)
        let cappedResult = chunker.rewriteConversationListRequest(capped)
        XCTAssertEqual(cappedResult.payload_limit_bytes, 256)
    }

    func testAccumulatorMergesHistoryResponses() async throws {
        let accumulator = ServerBackedRealtimeChunkAccumulator()
        let requestID = UUID(uuidString: "50000000-0000-0000-0000-000000000000")!
        let conversationID = UUID(uuidString: "60000000-0000-0000-0000-000000000000")!
        let messages = [
            MessageSnapshot(
                id: UUID(uuidString: "70000000-0000-0000-0000-000000000000")!,
                conversationId: conversationID,
                seq: 0,
                role: .user,
                text: "first",
                createdAt: Date(timeIntervalSince1970: 0),
                updatedAt: Date(timeIntervalSince1970: 0)
            ),
            MessageSnapshot(
                id: UUID(uuidString: "70000000-0000-0000-0000-000000000001")!,
                conversationId: conversationID,
                seq: 1,
                role: .assistant,
                text: "second",
                createdAt: Date(timeIntervalSince1970: 1),
                updatedAt: Date(timeIntervalSince1970: 1)
            )
        ]

        let partial = HistorySyncResponseEvent(
            request_id: requestID,
            conversation_id: conversationID,
            cursor: HistorySyncCursor(lastUpdatedAt: Date(timeIntervalSince1970: 1)),
            messages: [messages[0]],
            has_more: true
        )
        let final = HistorySyncResponseEvent(
            request_id: requestID,
            conversation_id: conversationID,
            cursor: HistorySyncCursor(lastUpdatedAt: Date(timeIntervalSince1970: 2), lastMessageID: messages[1].id),
            messages: [messages[1]],
            has_more: false
        )

        let firstResult = await accumulator.accumulateHistoryResponse(partial)
        XCTAssertNil(firstResult)
        let merged = await accumulator.accumulateHistoryResponse(final)
        XCTAssertEqual(merged?.messages.count, 2)
        XCTAssertEqual(merged?.cursor.lastMessageID, messages[1].id)
    }

    func testAccumulatorMergesConversationListResponses() async throws {
        let accumulator = ServerBackedRealtimeChunkAccumulator()
        let requestID = UUID(uuidString: "80000000-0000-0000-0000-000000000000")!

        let firstConversation = ConversationDTO(
            id: UUID(uuidString: "90000000-0000-0000-0000-000000000000")!,
            title: "One",
            created_at: Date(),
            last_activity_at: Date(),
            state: .idle,
            is_deleted: false
        )
        let first = ConversationListResponseEvent(
            request_id: requestID,
            conversations: [firstConversation],
            has_more: true
        )

        let secondConversation = ConversationDTO(
            id: UUID(uuidString: "90000000-0000-0000-0000-000000000001")!,
            title: "Two",
            created_at: Date(),
            last_activity_at: Date(),
            state: .idle,
            is_deleted: false
        )
        let second = ConversationListResponseEvent(
            request_id: requestID,
            conversations: [secondConversation],
            has_more: false
        )

        let incomplete = await accumulator.accumulateConversationListResponse(first)
        XCTAssertNil(incomplete)
        let merged = await accumulator.accumulateConversationListResponse(second)
        XCTAssertEqual(merged?.conversations.count, 2)
        XCTAssertEqual(merged?.has_more, false)
    }

    func testOutgoingHistoryChunkTrackerDropsIntermediateResponses() async {
        let tracker = ServerBackedOutgoingHistoryChunks()
        let requestID = UUID(uuidString: "A0000000-0000-0000-0000-000000000000")!
        await tracker.register(requestID: requestID, chunkCount: 3)

        let emitFirst = await tracker.shouldEmit(requestID: requestID)
        XCTAssertFalse(emitFirst)

        let emitSecond = await tracker.shouldEmit(requestID: requestID)
        XCTAssertFalse(emitSecond)

        let emitThird = await tracker.shouldEmit(requestID: requestID)
        XCTAssertTrue(emitThird)
    }

    func testPendingBlocksTrackAndClearHistoryResponse() async throws {
        var tracker = ServerBackedPendingBlockTracker()
        let requestID = UUID(uuidString: "B0000000-0000-0000-0000-000000000000")!
        let conversationID = UUID(uuidString: "C0000000-0000-0000-0000-000000000000")!
        let cursor = HistorySyncCursor(lastUpdatedAt: Date(timeIntervalSince1970: 0))
        let request = HistorySyncRequestEvent(
            request_id: requestID,
            conversation_id: conversationID,
            cursor: cursor,
            messages: [],
            conversation: nil
        )
        tracker.trackSend(try RealtimeEventEnvelope(request))
        XCTAssertEqual(
            tracker.pendingKinds(),
            Set([
                ServerBackedPendingBlockTracker.PendingKind(
                    kind: .historySync,
                    conversationID: conversationID
                )
            ])
        )

        let response = HistorySyncResponseEvent(
            request_id: requestID,
            conversation_id: conversationID,
            cursor: cursor,
            messages: [],
            has_more: false
        )
        tracker.handleAcknowledgement(try RealtimeEventEnvelope(response))
        XCTAssertTrue(tracker.pendingKinds().isEmpty)
    }

    func testPendingBlocksTrackMessageCreateResponse() async throws {
        var tracker = ServerBackedPendingBlockTracker()
        let requestID = UUID(uuidString: "D0000000-0000-0000-0000-000000000000")!
        let conversationID = UUID(uuidString: "E0000000-0000-0000-0000-000000000000")!
        let responseID = UUID(uuidString: "F0000000-0000-0000-0000-000000000000")!
        let request = ConversationItemsCreateEvent(
            request_id: requestID,
            conversation_id: conversationID,
            items: [
                .init(text: "Hi", id: UUID(uuidString: "F0000000-0000-0000-0000-000000000001")!)
            ],
            create_response: .init(
                response_id: responseID,
                reply_to: nil,
                model: "gpt",
                params: nil,
                prompt_mode: nil
            )
        )

        tracker.trackSend(try RealtimeEventEnvelope(request))
        XCTAssertEqual(
            tracker.pendingKinds(),
            Set([
                ServerBackedPendingBlockTracker.PendingKind(
                    kind: .messageCreate,
                    conversationID: conversationID
                )
            ])
        )

        let response = ConversationResponseCreatedEvent(
            conversation_id: conversationID,
            response_id: responseID,
            created_at: Date(),
            model: "gpt"
        )
        tracker.handleAcknowledgement(try RealtimeEventEnvelope(response))
        XCTAssertTrue(tracker.pendingKinds().isEmpty)
    }

    func testBlocksRecordedAndClearedOnSnapshotChange() async throws {
        var tracker = ServerBackedPendingBlockTracker()
        let requestID = UUID(uuidString: "AB000000-0000-0000-0000-000000000000")!
        let request = ConversationListRequestEvent(request_id: requestID, payload_limit_bytes: 0)
        tracker.trackSend(try RealtimeEventEnvelope(request))

        let registry = RealtimeBlocksRegistry(logger: Logger(label: "Tests.RealtimeBlocksRegistry"))
        let snapshot = makeServerBackedSnapshot(baseURL: "https://example.com")

        let pendingKinds = tracker.consumePendingKinds()
        for entry in pendingKinds {
            await registry.recordDisconnectAfterSend(
                kind: entry.kind,
                snapshot: snapshot,
                conversationID: entry.conversationID
            )
        }

        let isBlocked = await registry.isBlocked(kind: .conversationList, conversationID: nil)
        XCTAssertTrue(isBlocked)

        let updatedSnapshot = makeServerBackedSnapshot(baseURL: "https://example.com/other")
        await registry.updateSnapshot(updatedSnapshot)
        let isCleared = await registry.isBlocked(kind: .conversationList, conversationID: nil)
        XCTAssertFalse(isCleared)
    }
}

private func makeServerBackedSnapshot(baseURL: String) -> ProviderSnapshot {
    ProviderSnapshot(
        id: UUID(),
        capability: .llm,
        kind: .serverBacked,
        label: "ServerBacked",
        baseURL: baseURL,
        authKind: .none,
        keychainRef: "",
        credentials: nil,
        updatedAt: Date(),
        params: .init()
    )
}
