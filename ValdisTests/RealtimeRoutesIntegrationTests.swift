import XCTest
import Vapor
@testable import Valdis
@MainActor
final class RealtimeRoutesIntegrationTests: XCTestCase {
    func testRealtimeInferenceCompletesThroughLocalPipeline() async throws {
        let system = try await makeIntegrationSystem()
        _ = try await system.configureProvider(kind: .ollama)

        let clientId = UUID()
        let conversationId = UUID()
        let messageId = UUID()
        let requestId = UUID()
        let responseId = UUID()

        let responseEnvelope = ConversationItemsCreateEvent.ResponseEnvelope(
            response_id: responseId,
            reply_to: messageId,
            model: "integration-model",
            params: nil
        )
        let ingestEvent = ConversationItemsCreateEvent(
            request_id: requestId,
            conversation_id: conversationId,
            items: [.init(text: "Hello from realtime", id: messageId)],
            create_response: responseEnvelope
        )

        await system.routes.handleConversationItemsCreate(ingestEvent, clientId: clientId)

        let snapshots = try await system.waitForAssistantMessage(conversationId: conversationId)
        XCTAssertEqual(snapshots.count, 2)
        XCTAssertEqual(snapshots.map(\.role), [.user, .assistant])
        XCTAssertEqual(snapshots.last?.text, "Echo: Hello from realtime")

        let recordedRequests = await system.capabilityHandler.requests()
        XCTAssertEqual(recordedRequests.count, 1)
        XCTAssertEqual(recordedRequests.first?.history.map(\.text).last, "Hello from realtime")
        XCTAssertEqual(recordedRequests.first?.modelID, responseEnvelope.model)

        let conversation = try await system.storage.conversations.snapshot(conversationId)
        XCTAssertEqual(conversation?.state, .idle)

        let errors = await system.eventEmitter.errors
        XCTAssertTrue(errors.isEmpty)
    }

    func testServerBackedProviderTriggersLegacyGuard() async throws {
        let system = try await makeIntegrationSystem()
        _ = try await system.configureProvider(kind: .serverBacked)

        let clientId = UUID()
        let conversationId = UUID()
        let messageId = UUID()

        let ingestEvent = ConversationItemsCreateEvent(
            request_id: UUID(),
            conversation_id: conversationId,
            items: [.init(text: "Should route remotely", id: messageId)],
            create_response: .init(
                response_id: UUID(),
                reply_to: messageId,
                model: "integration-model",
                params: nil
            )
        )

        await system.routes.handleConversationItemsCreate(ingestEvent, clientId: clientId)

        let recordedRequests = await system.capabilityHandler.requests()
        XCTAssertTrue(recordedRequests.isEmpty)

        let messages = try await system.storage.messages.orderedMessages(conversationId: conversationId)
        XCTAssertTrue(messages.isEmpty)

        let errors = await system.eventEmitter.errors
        XCTAssertEqual(errors.count, 1)
        XCTAssertTrue(errors.allSatisfy { $0.contains("server-backed") })
    }

    func testServerBackedBaseURLChangeUpdatesSessionState() async throws {
        let system = try await makeIntegrationSystem()
        let providerID = UUID()

        _ = try await system.configureProvider(
            kind: .serverBacked,
            providerID: providerID,
            baseURL: "https://primary.example"
        )
        var state = await system.stateRegistry.currentState(for: .llm)
        XCTAssertEqual(state.provider?.baseURL, "https://primary.example")

        _ = try await system.configureProvider(
            kind: .serverBacked,
            providerID: providerID,
            baseURL: "https://secondary.example"
        )
        try await system.waitUntilConnected()
        state = await system.stateRegistry.currentState(for: .llm)
        XCTAssertEqual(state.provider?.baseURL, "https://secondary.example")
    }

    func testAttachmentUploadIngestOverwritesDurableFileForSameAttachmentID() async throws {
        let system = try await makeIntegrationSystem()
        let attachmentID = UUID()
        let conversationID = UUID()
        let firstPayload = Data([0x01, 0x02, 0x03, 0x04])
        let secondPayload = Data([0xAA, 0xBB, 0xCC, 0xDD, 0xEE])

        let firstAck = try await system.routes.ingestAttachmentUpload(
            conversationID: conversationID,
            attachmentID: attachmentID,
            bytes: firstPayload,
            providedMimeType: "image/jpeg"
        )
        XCTAssertEqual(firstAck.attachment_id, attachmentID)

        let secondAck = try await system.routes.ingestAttachmentUpload(
            conversationID: conversationID,
            attachmentID: attachmentID,
            bytes: secondPayload,
            providedMimeType: "image/jpeg"
        )
        XCTAssertEqual(secondAck.attachment_id, attachmentID)

        let snapshot = try await system.storage.attachments.snapshot(attachmentID)
        XCTAssertNotNil(snapshot)
        XCTAssertEqual(snapshot?.byteSize, Int64(secondPayload.count))

        guard
            let rootURL = AttachmentFileCleanup.attachmentsRootURL(createIfMissing: false),
            let relativePath = snapshot?.originalRelativePath
        else {
            XCTFail("Attachment file path unavailable")
            return
        }
        let storedURL = rootURL.appendingPathComponent(relativePath, isDirectory: false)
        let storedBytes = try Data(contentsOf: storedURL)
        XCTAssertEqual(storedBytes, secondPayload)
    }

    func testAttachmentUploadIngestWithEmptyExistingPathKeepsRootAndStoresFile() async throws {
        let system = try await makeIntegrationSystem()
        let attachmentID = UUID()
        let conversationID = UUID()
        let payload = Data([0x10, 0x20, 0x30, 0x40])

        let placeholder = AttachmentSnapshot(
            id: attachmentID,
            conversationId: IdGenerator.null,
            kind: .image,
            mimeType: "image/jpeg",
            width: 0,
            height: 0,
            byteSize: 0,
            sha256: "",
            originalRelativePath: "",
            previewRelativePath: "",
            createdAt: Date(),
            caption: ""
        )
        try await system.storage.attachments.upsert(placeholder)

        let ack = try await system.routes.ingestAttachmentUpload(
            conversationID: conversationID,
            attachmentID: attachmentID,
            bytes: payload,
            providedMimeType: "image/jpeg"
        )
        XCTAssertEqual(ack.attachment_id, attachmentID)

        let snapshot = try await system.storage.attachments.snapshot(attachmentID)
        XCTAssertNotNil(snapshot)
        XCTAssertEqual(snapshot?.byteSize, Int64(payload.count))
        XCTAssertFalse(snapshot?.originalRelativePath.isEmpty ?? true)

        guard
            let rootURL = AttachmentFileCleanup.attachmentsRootURL(createIfMissing: false),
            let relativePath = snapshot?.originalRelativePath
        else {
            XCTFail("Attachment file path unavailable")
            return
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: rootURL.path))

        let storedURL = rootURL.appendingPathComponent(relativePath, isDirectory: false)
        let storedBytes = try Data(contentsOf: storedURL)
        XCTAssertEqual(storedBytes, payload)
    }

    func testAttachmentDownloadPayloadReturnsStoredBytesAndMimeType() async throws {
        let system = try await makeIntegrationSystem()
        let attachmentID = UUID()
        let conversationID = UUID()
        let payload = Data([0xAB, 0xCD, 0xEF])

        _ = try await system.routes.ingestAttachmentUpload(
            conversationID: conversationID,
            attachmentID: attachmentID,
            bytes: payload,
            providedMimeType: "image/png"
        )

        let downloaded = try await system.routes.downloadAttachmentPayload(attachmentID: attachmentID)
        XCTAssertEqual(downloaded.bytes, payload)
        XCTAssertEqual(downloaded.mimeType, "image/png")
    }
}
