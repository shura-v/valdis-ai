import XCTest
@testable import Valdis

extension ServerBackedMessageFacetTests {
    func testStateOnlyStopPreservesClearedTitleActivityAndDeletionAndRelaysItsScope() async throws {
        let storage = try Storage.makeInMemoryTestStorage()
        let repo = storage.conversations
        let emitter = ServerBackedFacetRecordingEventEmitter()
        let facet = ServerBackedMessageFacet(conversations: .live(storageClient: .live(storage: storage)), eventEmitter: emitter)
        let created = Date(timeIntervalSince1970: 100)
        let activity = Date(timeIntervalSince1970: 120)
        let id = try await repo.create(title: "Before", createdAt: created)
        try await repo.markActivity(conversationId: id, at: activity)
        try await repo.updateState(conversationId: id, state: .error, lastErrorMessage: "Failure", lastAppErrorCode: .provider(.misconfigured))
        try await repo.rename(id, title: nil)

        let stale = Date(timeIntervalSince1970: 50)
        let dto = ConversationDTO(id: id, title: "Before", created_at: stale, last_activity_at: stale, state: .idle)
        let stop = ConversationUpdatedEvent(conversation_id: id, conversation: dto, state_only: true)
        await facet.handleConversationUpdated(try roundTrip(stop))

        let existing = try await repo.snapshot(id)
        XCTAssertEqual(existing, ConversationSnapshot(id: id, title: nil, createdAt: created, lastActivityAt: activity, state: .idle))
        let relayed = await emitter.conversationUpdates
        XCTAssertEqual(relayed, [stop])

        try await repo.delete(id)
        await facet.handleConversationUpdated(stop)
        let deleted = try await repo.deletionState(for: id)
        XCTAssertEqual(deleted, true)
    }

    func testConversationUpdateImportsFullDTOWhenRecordIsMissingOrStateOnlyIsNotTrue() async throws {
        let storage = try Storage.makeInMemoryTestStorage()
        let repo = storage.conversations
        let facet = ServerBackedMessageFacet(
            conversations: .live(storageClient: .live(storage: storage)),
            eventEmitter: ServerBackedFacetNoopEventEmitter()
        )
        let id = UUID()
        let date = Date(timeIntervalSince1970: 100)
        let full = ConversationDTO(id: id, title: "Imported", created_at: date, last_activity_at: date,
                                   last_error_message: "Failure", last_app_error_code: AppErrorCode.provider(.misconfigured).stableCode, state: .error)
        for stateOnly: Bool? in [true, nil, false] {
            // The first event inserts the row. Legacy and explicit false must overwrite subsequent edits.
            if stateOnly != true {
                try await repo.rename(id, title: nil)
                try await repo.delete(id)
            }
            let event = ConversationUpdatedEvent(conversation_id: id, conversation: full, state_only: stateOnly)
            await facet.handleConversationUpdated(try roundTrip(event))
            let snapshot = try await repo.snapshot(id)
            XCTAssertEqual(snapshot.map(ConversationDTO.init(snapshot:)), full)
        }
    }

    private func roundTrip(_ event: ConversationUpdatedEvent) throws -> ConversationUpdatedEvent {
        let wire = try RealtimeEventCodec.encode(event)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: wire) as? [String: Any])
        let payload = try XCTUnwrap(object["payload"] as? [String: Any])
        let legacyKeys: Set<String> = ["conversation_id", "conversation"]
        XCTAssertEqual(Set(payload.keys), event.state_only == nil ? legacyKeys : legacyKeys.union(["state_only"]))
        XCTAssertEqual(payload["state_only"] as? Bool, event.state_only)
        let decoded = try XCTUnwrap(RealtimeEventCodec.decode(wire) as? ConversationUpdatedEvent)
        XCTAssertEqual(decoded, event)
        return decoded
    }
}
