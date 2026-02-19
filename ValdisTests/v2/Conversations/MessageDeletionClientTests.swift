import XCTest
@testable import Valdis

final class MessageDeletionClientTests: XCTestCase {
    func testDeleteMessageSoftDeletesMessageAndKeepsAttachments() async throws {
        let storage = try Storage.makeInMemoryTestStorage()
        let storageClient = StorageClient.live(storage: storage)
        let messagesClient = MessagesClient.live(repo: storage.messages)
        let attachmentDeletionClient = AttachmentDeletionClient.live(
            storageAttachments: storageClient.attachments
        )
        let deletionClient = MessageDeletionClient.live(
            messages: messagesClient,
            attachments: attachmentDeletionClient
        )

        let conversationID = UUID()
        let messageID = UUID()
        let attachmentID = UUID()
        let now = Date(timeIntervalSince1970: 1_700_123_456)

        try await storage.conversations.create(
            id: conversationID,
            title: "Test",
            createdAt: now,
            state: .idle
        )
        try await storage.attachments.upsert(
            AttachmentSnapshot(
                id: attachmentID,
                mimeType: "image/jpeg",
                width: 1024,
                height: 768,
                byteSize: 123_456,
                sha256: "abc",
                originalRelativePath: "images/test.jpg",
                previewRelativePath: "images/test-preview.jpg",
                createdAt: now
            )
        )
        try await storage.messages.insert(
            MessageSnapshot(
                id: messageID,
                conversationId: conversationID,
                seq: 1,
                isDeleted: false,
                role: .user,
                text: "Hello",
                createdAt: now,
                updatedAt: now,
                attachmentIDs: [attachmentID]
            )
        )

        try await deletionClient.deleteMessage(messageID)

        let message = try await messagesClient.snapshot(messageID)
        XCTAssertNotNil(message)
        XCTAssertEqual(message?.isDeleted, true)

        let attachment = try await storage.attachments.snapshot(attachmentID)
        XCTAssertNotNil(attachment)
    }
}
