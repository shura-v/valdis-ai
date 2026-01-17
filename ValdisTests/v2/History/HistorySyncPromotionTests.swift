import ComposableArchitecture
import Logging
import XCTest

@testable import Valdis

@MainActor
final class HistorySyncPromotionTests: XCTestCase {
    func testHistorySyncPromotesPendingTemps() async {
        let conversationID = UUID()
        let messageID = UUID()
        let timestamp = Date(timeIntervalSince1970: 1_700_000_000)

        let pendingTemp = TempMessageSnapshot(
            id: messageID,
            conversationId: conversationID,
            role: .user,
            text: "Hello pending",
            createdAt: timestamp,
            updatedAt: timestamp,
            isAcknowledged: false
        )

        let durable = MessageSnapshot(
            id: messageID,
            conversationId: conversationID,
            seq: 1,
            isDeleted: false,
            role: .user,
            text: "Hello pending",
            createdAt: timestamp,
            updatedAt: timestamp
        )

        let promoted = LockIsolated<[UUID]>([])
        let pending = LockIsolated([pendingTemp])

        let tempHistory = StorageTempHistoryClient(
            createConversation: { _ in },
            createMessage: { _ in },
            promoteConversation: { _, _ in },
            promoteMessage: { temp, durable in
                promoted.withValue { $0.append(durable.id) }
                pending.withValue { snapshots in
                    snapshots.removeAll { $0.id == temp.id }
                }
                return MessagePromotionResult(
                    promotedMessageIDs: [durable.id],
                    cursor: MessagePromotionCursor(lastSyncTimestamp: durable.updatedAt, lastMessageID: durable.id),
                    didAdvanceCursor: true
                )
            },
            hasPendingMessages: { _ in false },
            pendingMessages: { conversationId in
                pending.withValue { snapshots in
                    snapshots.filter { $0.conversationId == conversationId }
                }
            },
            markMessagesAcknowledged: { _ in },
            deleteConversation: { _ in },
            deleteMessage: { _ in },
            conversationSnapshot: { _ in nil }
        )

        var messagesClient = MessagesClient.testValue
        messagesClient.upsert = { _ in }

        let conversationsClient = StorageConversationsClient(
            importConversation: { _ in },
            importConversations: { _ in },
            create: { _, _, _ in UUID() },
            createWithId: { _, _, _, _ in },
            upsert: { _ in },
            rename: { _, _ in nil },
            delete: { _ in nil },
            markActivity: { _, _ in },
            updateState: { _, _, _ in },
            setDeletionState: { _, _ in },
            deletionState: { _ in nil },
            snapshot: { _ in nil },
            listOrderedByActivity: { [] }
        )

        let historyState = InMemoryHistoryState()

        let actor = HistoryClientActor(
            logger: Logger(label: "HistorySyncPromotionTests"),
            capabilitySessions: .noop,
            historyState: historyState,
            conversations: conversationsClient,
            messages: messagesClient,
            tempHistory: tempHistory,
            sessionPolicy: SessionPolicy(),
            uuid: IdGenerator {
                UUID()
            }
        )

        let response = HistorySyncResponseEvent(
            request_id: UUID(),
            conversation_id: conversationID,
            cursor: HistorySyncCursor(lastUpdatedAt: timestamp, lastMessageID: messageID),
            messages: [durable],
            has_more: false
        )

        await actor.applyResponse(
            response: response,
            conversationID: conversationID,
            provider: Optional<ProviderSnapshot>.none
        )

        XCTAssertEqual(promoted.value, [messageID])
        XCTAssertTrue(pending.value.isEmpty)
    }
}

private final class InMemoryHistoryState: HistorySyncStateClientType {
    func loadCursor(for conversationID: UUID) async -> HistorySyncCursor { HistorySyncCursor() }
    func saveCursor(_ cursor: HistorySyncCursor, for conversationID: UUID) async throws {}
    func removeCursor(for conversationID: UUID) async throws {}
    func resetState() async throws {}
    func hasCompletedInitialSync(for conversationID: UUID) async -> Bool { false }
    func markInitialSyncCompleted(for conversationID: UUID) async throws {}
    func clearInitialSyncState(for conversationID: UUID) async throws {}
}
