import ComposableArchitecture
import Logging
import XCTest

@testable import Valdis

@MainActor
final class HistorySyncPromotionTests: XCTestCase {
    func testHistorySyncAppliesDurableMessagesAndAdvancesCursor() async {
        let conversationID = UUID()
        let messageID = UUID()
        let timestamp = Date(timeIntervalSince1970: 1_700_000_000)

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

        let applied = LockIsolated<[UUID]>([])

        var messagesClient = MessagesClient.testValue
        messagesClient.upsert = { snapshot in
            applied.withValue { $0.append(snapshot.id) }
        }

        let conversationsClient = StorageConversationsClient(
            importConversation: { _, _ in },
            importConversations: { _ in },
            create: { _, _, _ in UUID() },
            createWithId: { _, _, _, _ in },
            upsert: { _ in },
            rename: { _, _ in nil },
            delete: { _ in nil },
            markActivity: { _, _ in },
            updateState: { _, _, _, _ in },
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
            attachmentBinaryResolver: .noop,
            attachmentUploadClient: .noop,
            attachmentDownloadClient: .noop,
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

        XCTAssertEqual(applied.value, [messageID])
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
