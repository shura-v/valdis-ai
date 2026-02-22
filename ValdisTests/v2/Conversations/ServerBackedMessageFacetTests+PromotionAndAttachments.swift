import Vapor
import XCTest
@testable import Valdis

extension ServerBackedMessageFacetTests {
    func testHandleMessageCreatedPromotesRecords() async throws {
        let storage = try Storage.makeInMemoryTestStorage()
        let storageClient = StorageClient.live(storage: storage)
        let conversationsClient = ConversationsClient.live(storageClient: storageClient)
        let facet = ServerBackedMessageFacet(
            conversations: conversationsClient,
            messages: MessagesClient.live(repo: storage.messages),
            eventEmitter: ServerBackedFacetNoopEventEmitter(),
            dateProvider: .init(now: { Date(timeIntervalSince1970: 1_700_000_000) })
        )

        let conversationID = UUID()
        try await storage.conversations.create(
            id: conversationID,
            createdAt: Date(),
            state: .idle
        )

        let event = ConversationItemAddedEvent(
            conversationID: conversationID,
            messageID: UUID(),
            seq: 1,
            role: .assistant,
            text: "Hi there",
            createdAt: Date(timeIntervalSince1970: 1_700_000_200),
            updatedAt: Date(timeIntervalSince1970: 1_700_000_200),
            isDeleted: false
        )

        await facet.handleMessageCreated(event)

        let durableMessage = try await storage.messages.getSnapshot(event.messageID)
        XCTAssertEqual(durableMessage?.text, "Hi there")
        XCTAssertEqual(durableMessage?.role, .assistant)

        let activity = try await storage.conversations.snapshot(conversationID)
        XCTAssertEqual(activity?.lastActivityAt, event.updatedAt)
    }

    func testHandleMessageCreatedDownloadsMissingAttachments() async throws {
        let storage = try Storage.makeInMemoryTestStorage()
        let storageClient = StorageClient.live(storage: storage)
        let conversationsClient = ConversationsClient.live(storageClient: storageClient)
        let provider = makeServerBackedFacetSnapshot()
        let sessionState = makeServerBackedFacetSessionState(provider: provider)
        let downloadRecorder = ServerBackedFacetAttachmentDownloadRecorder()
        let missingAttachmentID = UUID()
        let facet = ServerBackedMessageFacet(
            conversations: conversationsClient,
            messages: MessagesClient.live(repo: storage.messages),
            attachmentBinaryResolver: .init(
                resolve: { attachmentIDs in
                    guard attachmentIDs == [missingAttachmentID] else {
                        XCTFail("Unexpected attachment IDs")
                        return []
                    }
                    throw AttachmentBinaryResolverError.attachmentNotFound(missingAttachmentID)
                }
            ),
            attachmentDownloadClient: downloadRecorder.makeClient(),
            eventEmitter: ServerBackedFacetNoopEventEmitter(),
            capabilitySessions: CapabilitySessionsClient(
                current: { capability in
                    capability == .llm ? sessionState : nil
                },
                observeStream: { _, _ in AsyncStream { $0.finish() } },
                observeHistory: { _ in AsyncStream { $0.finish() } },
                withLlmSession: { _ in },
                withSttSession: { _ in },
                withTtsSession: { _ in },
                withHistorySession: { _ in },
                historySessionSnapshot: { nil },
                updateInventory: { _, _ in },
                refreshInventory: { _ in },
                ensurePersistentConnections: { }
            )
        )

        let conversationID = UUID()
        try await storage.conversations.create(
            id: conversationID,
            createdAt: Date(),
            state: .idle
        )

        let event = ConversationItemAddedEvent(
            conversation_id: conversationID,
            message: MessageDTO(
                id: UUID(),
                conversation_id: conversationID,
                seq: 1,
                is_deleted: false,
                role: .assistant,
                kind: .chat,
                text: "Image response",
                attachment_ids: [missingAttachmentID],
                created_at: Date(timeIntervalSince1970: 1_700_000_210),
                updated_at: Date(timeIntervalSince1970: 1_700_000_210)
            )
        )

        await facet.handleMessageCreated(event)

        let downloads = await downloadRecorder.records()
        XCTAssertEqual(downloads.count, 1)
        XCTAssertEqual(downloads.first?.providerID, provider.id)
        XCTAssertEqual(downloads.first?.conversationID, conversationID)
        XCTAssertEqual(downloads.first?.attachmentID, missingAttachmentID)
    }

    func testHandleMessageCreatedSkipsDownloadWhenAttachmentBinaryExists() async throws {
        let storage = try Storage.makeInMemoryTestStorage()
        let storageClient = StorageClient.live(storage: storage)
        let conversationsClient = ConversationsClient.live(storageClient: storageClient)
        let downloadRecorder = ServerBackedFacetAttachmentDownloadRecorder()
        let attachmentID = UUID()
        let facet = ServerBackedMessageFacet(
            conversations: conversationsClient,
            messages: MessagesClient.live(repo: storage.messages),
            attachmentBinaryResolver: .init(
                resolve: { attachmentIDs in
                    guard attachmentIDs == [attachmentID] else {
                        XCTFail("Unexpected attachment IDs")
                        return []
                    }
                    return [
                        ResolvedAttachmentBinary(
                            id: attachmentID,
                            kind: .image,
                            mimeType: "image/jpeg",
                            fileURL: URL(fileURLWithPath: "/tmp/\(attachmentID.uuidString).jpg"),
                            bytes: Data([0x01])
                        )
                    ]
                }
            ),
            attachmentDownloadClient: downloadRecorder.makeClient(),
            eventEmitter: ServerBackedFacetNoopEventEmitter()
        )

        let conversationID = UUID()
        try await storage.conversations.create(
            id: conversationID,
            createdAt: Date(),
            state: .idle
        )

        let event = ConversationItemAddedEvent(
            conversation_id: conversationID,
            message: MessageDTO(
                id: UUID(),
                conversation_id: conversationID,
                seq: 1,
                is_deleted: false,
                role: .assistant,
                kind: .chat,
                text: "Image response",
                attachment_ids: [attachmentID],
                created_at: Date(timeIntervalSince1970: 1_700_000_220),
                updated_at: Date(timeIntervalSince1970: 1_700_000_220)
            )
        )

        await facet.handleMessageCreated(event)

        let downloads = await downloadRecorder.records()
        XCTAssertTrue(downloads.isEmpty)
    }

    func testHandleMessageUpdatedPromotesRecords() async throws {
        let storage = try Storage.makeInMemoryTestStorage()
        let storageClient = StorageClient.live(storage: storage)
        let conversationsClient = ConversationsClient.live(storageClient: storageClient)
        let facet = ServerBackedMessageFacet(
            conversations: conversationsClient,
            messages: MessagesClient.live(repo: storage.messages),
            eventEmitter: ServerBackedFacetNoopEventEmitter(),
            dateProvider: .init(now: { Date(timeIntervalSince1970: 1_700_000_000) })
        )

        let conversationID = UUID()
        let messageID = UUID()
        try await storage.conversations.create(
            id: conversationID,
            createdAt: Date(),
            state: .idle
        )

        let original = MessageSnapshot(
            id: messageID,
            conversationId: conversationID,
            seq: 1,
            isDeleted: false,
            role: .assistant,
            text: "Original",
            createdAt: Date(timeIntervalSince1970: 1_700_000_100),
            updatedAt: Date(timeIntervalSince1970: 1_700_000_100),
            attachmentIDs: [UUID()]
        )
        try await storage.messages.upsert(original)

        let updatedAt = Date(timeIntervalSince1970: 1_700_000_300)
        let updatedAttachmentID = UUID()
        let updatedEvent = ConversationItemUpdatedEvent(
            conversation_id: conversationID,
            message: MessageDTO(
                id: messageID,
                conversation_id: conversationID,
                seq: 1,
                is_deleted: false,
                role: .assistant,
                text: "Updated text",
                attachment_ids: [updatedAttachmentID],
                created_at: original.createdAt,
                updated_at: updatedAt
            )
        )

        await facet.handleMessageUpdated(updatedEvent)

        let durableMessage = try await storage.messages.getSnapshot(messageID)
        XCTAssertEqual(durableMessage?.text, "Updated text")
        XCTAssertEqual(durableMessage?.updatedAt, updatedAt)
        XCTAssertEqual(durableMessage?.attachmentIDs, [updatedAttachmentID])

        let activity = try await storage.conversations.snapshot(conversationID)
        XCTAssertEqual(activity?.lastActivityAt, updatedAt)
    }

    func testHandleConversationDeletedRemovesDurableMessages() async throws {
        let storage = try Storage.makeInMemoryTestStorage()
        let storageClient = StorageClient.live(storage: storage)
        let conversationsClient = ConversationsClient.live(storageClient: storageClient)
        let messageDeletionClient = MessageDeletionClient.live(
            messages: MessagesClient.live(repo: storage.messages),
            attachments: AttachmentDeletionClient.live(storageAttachments: storageClient.attachments)
        )
        let conversationDeletionClient = ConversationDeletionClient.live(
            conversations: conversationsClient,
            messages: messageDeletionClient
        )
        let facet = ServerBackedMessageFacet(
            conversations: conversationsClient,
            messages: MessagesClient.live(repo: storage.messages),
            conversationDeletion: conversationDeletionClient,
            eventEmitter: ServerBackedFacetNoopEventEmitter()
        )

        let conversationID = UUID()
        try await storage.conversations.create(
            id: conversationID,
            createdAt: Date(),
            state: .idle
        )

        let now = Date(timeIntervalSince1970: 1_700_000_500)
        try await storage.messages.upsert(
            MessageSnapshot(
                id: UUID(),
                conversationId: conversationID,
                seq: 1,
                role: .user,
                text: "Question",
                createdAt: now,
                updatedAt: now
            )
        )
        try await storage.messages.upsert(
            MessageSnapshot(
                id: UUID(),
                conversationId: conversationID,
                seq: 2,
                role: .assistant,
                text: "Answer",
                createdAt: now.addingTimeInterval(1),
                updatedAt: now.addingTimeInterval(1)
            )
        )

        await facet.handleConversationDeleted(ConversationDeletedEvent(conversation_id: conversationID))

        let deletionState = try await storage.conversations.deletionState(for: conversationID)
        XCTAssertEqual(deletionState, true)
        let remaining = try await storage.messages.orderedMessages(conversationId: conversationID)
        XCTAssertTrue(remaining.isEmpty)
    }

    func testLateUserPromotionKeepsAssistantAsLatest() async throws {
        let storage = try Storage.makeInMemoryTestStorage()
        let storageClient = StorageClient.live(storage: storage)
        let conversationsClient = ConversationsClient.live(storageClient: storageClient)
        let facet = ServerBackedMessageFacet(
            conversations: conversationsClient,
            messages: MessagesClient.live(repo: storage.messages),
            eventEmitter: ServerBackedFacetNoopEventEmitter(),
            dateProvider: .init(now: { Date(timeIntervalSince1970: 1_700_000_000) })
        )

        let conversationID = UUID()
        try await storage.conversations.create(
            id: conversationID,
            createdAt: Date(),
            state: .idle
        )

        let assistantEvent = ConversationItemAddedEvent(
            conversationID: conversationID,
            messageID: UUID(),
            seq: 1,
            role: .assistant,
            text: "Response",
            createdAt: Date(timeIntervalSince1970: 1_700_000_100),
            updatedAt: Date(timeIntervalSince1970: 1_700_000_100)
        )

        await facet.handleMessageCreated(assistantEvent)

        let userEvent = ConversationItemAddedEvent(
            conversationID: conversationID,
            messageID: UUID(),
            seq: 0,
            role: .user,
            text: "Question",
            createdAt: Date(timeIntervalSince1970: 1_700_000_050),
            updatedAt: Date(timeIntervalSince1970: 1_700_000_050)
        )

        await facet.handleMessageCreated(userEvent)

        let ordered = try await storage.messages.orderedMessages(conversationId: conversationID)
        XCTAssertEqual(ordered.last?.role, .assistant)
    }

}
