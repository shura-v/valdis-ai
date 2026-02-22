import Vapor
import XCTest
@testable import Valdis

final class ServerBackedMessageFacetTests: XCTestCase {
    func testStageCreatesDurableConversationWithoutTempConversation() async throws {
        let storage = try Storage.makeInMemoryTestStorage()
        let storageClient = StorageClient.live(storage: storage)
        let conversationsClient = ConversationsClient.live(storageClient: storageClient)
        let facet = ServerBackedMessageFacet(
            conversations: conversationsClient,
            messages: MessagesClient.live(repo: storage.messages),
            eventEmitter: NoopEventEmitter(),
            dateProvider: .init(now: { Date(timeIntervalSince1970: 1_700_000_000) })
        )

        let conversationID = UUID()
        let messageID = UUID()
        let provider = makeServerBackedSnapshot()
        let createdAt = Date(timeIntervalSince1970: 1_700_000_000)

        let request = ServerBackedMessageStageRequest(
            provider: provider,
            conversationID: conversationID,
            messageID: messageID,
            text: "Hello",
            createdAt: createdAt,
            isNewConversation: true
        )

        try await facet.stage(request)

        let durable = try await storage.conversations.snapshot(conversationID)
        XCTAssertNotNil(durable)
        XCTAssertEqual(durable?.state, .idle)

        let staged = try await storage.messages.snapshot(messageID)
        XCTAssertEqual(staged?.id, messageID)
        XCTAssertEqual(staged?.text, "Hello")
        XCTAssertEqual(staged?.role, .user)

        let dto = ConversationDTO(
            id: conversationID,
            title: nil,
            created_at: createdAt,
            last_activity_at: createdAt,
            state: .streaming
        )
        await facet.handleConversationUpdated(
            ConversationUpdatedEvent(
                conversation_id: conversationID,
                conversation: dto
            )
        )

        let updated = try await storage.conversations.snapshot(conversationID)
        XCTAssertEqual(updated?.state, .streaming)
    }

    func testSubmitDispatchesInferenceCommand() async throws {
        let storage = try Storage.makeInMemoryTestStorage()
        let storageClient = StorageClient.live(storage: storage)
        let conversationsClient = ConversationsClient.live(storageClient: storageClient)
        let provider = makeServerBackedSnapshot()
        let sessionState = makeSessionState(provider: provider)
        let inferenceRecorder = InferenceSessionsRecorder(states: [sessionState])
        let inferenceSessions = inferenceRecorder.makeClient()
        let facet = ServerBackedMessageFacet(
            conversations: conversationsClient,
            messages: MessagesClient.live(repo: storage.messages),
            eventEmitter: NoopEventEmitter(),
            dateProvider: .init(now: { Date(timeIntervalSince1970: 1_700_000_000) }),
            inferenceSessions: inferenceSessions
        )

        let conversationID = UUID()
        let createdAt = Date(timeIntervalSince1970: 1_700_000_100)

        try await facet.stage(
            ServerBackedMessageStageRequest(
                provider: provider,
                conversationID: conversationID,
                messageID: UUID(),
                text: "Hello",
                createdAt: createdAt,
                isNewConversation: true
            )
        )

        let messageID = UUID()
        let responseID = UUID()
        _ = try await facet.submit(
            ServerBackedMessageSubmitRequest(
                provider: provider,
                conversationID: conversationID,
                requestID: messageID,
                responseID: responseID,
                items: [.init(text: "Hello", id: messageID)],
                model: "gpt",
                params: nil
            )
        )

        let commands = await inferenceRecorder.waitForCommands(count: 1)
        XCTAssertEqual(commands.count, 1)
        XCTAssertEqual(commands.first?.request.conversationID, conversationID)
        XCTAssertEqual(commands.first?.request.items.first?.id, messageID)
        XCTAssertEqual(commands.first?.request.modelID, "gpt")
        XCTAssertEqual(commands.first?.request.responseID, responseID)
        XCTAssertEqual(commands.first?.sessionState.provider?.id, provider.id)

        let snapshot = try await storage.conversations.snapshot(conversationID)
        XCTAssertEqual(snapshot?.state, .idle)
    }

    func testResumeResponseDispatchesInferenceCommand() async throws {
        let storage = try Storage.makeInMemoryTestStorage()
        let storageClient = StorageClient.live(storage: storage)
        let conversationsClient = ConversationsClient.live(storageClient: storageClient)
        let provider = makeServerBackedSnapshot()
        let sessionState = makeSessionState(provider: provider)
        let inferenceRecorder = InferenceSessionsRecorder(states: [sessionState])
        let facet = ServerBackedMessageFacet(
            conversations: conversationsClient,
            messages: MessagesClient.live(repo: storage.messages),
            eventEmitter: NoopEventEmitter(),
            dateProvider: .init(now: { Date(timeIntervalSince1970: 1_700_000_200) }),
            inferenceSessions: inferenceRecorder.makeClient()
        )

        let conversationID = UUID()

        let resumeRequest = ServerBackedResponseResumeRequest(
            provider: provider,
            conversationID: conversationID,
            requestID: UUID(),
            responseID: UUID(),
            model: "gpt",
            params: nil,
            replyTo: nil
        )

        try await facet.resumeResponse(resumeRequest)
        try await Task.sleep(nanoseconds: 20_000_000)
        let resumeCommands = await inferenceRecorder.resumeCommands
        XCTAssertEqual(resumeCommands.count, 1)
        XCTAssertEqual(resumeCommands.first?.request.conversationID, conversationID)
        XCTAssertEqual(resumeCommands.first?.request.requestID, resumeRequest.requestID)
        XCTAssertEqual(resumeCommands.first?.request.responseID, resumeRequest.responseID)
    }

    func testSubmitAnchorsResponseToNewestBufferedMessage() async throws {
        let storage = try Storage.makeInMemoryTestStorage()
        let storageClient = StorageClient.live(storage: storage)
        let conversationsClient = ConversationsClient.live(storageClient: storageClient)
        let provider = makeServerBackedSnapshot()
        let sessionState = makeSessionState(provider: provider)
        let inferenceRecorder = InferenceSessionsRecorder(states: [sessionState])
        let facet = ServerBackedMessageFacet(
            conversations: conversationsClient,
            messages: MessagesClient.live(repo: storage.messages),
            eventEmitter: NoopEventEmitter(),
            dateProvider: .init(now: { Date(timeIntervalSince1970: 1_700_000_500) }),
            inferenceSessions: inferenceRecorder.makeClient()
        )

        let conversationID = UUID()
        let firstMessageID = UUID()
        let secondMessageID = UUID()
        let createdAt = Date(timeIntervalSince1970: 1_700_000_500)

        try await facet.stage(
            ServerBackedMessageStageRequest(
                provider: provider,
                conversationID: conversationID,
                messageID: firstMessageID,
                text: "First",
                createdAt: createdAt,
                isNewConversation: true
            )
        )

        try await facet.stage(
            ServerBackedMessageStageRequest(
                provider: provider,
                conversationID: conversationID,
                messageID: secondMessageID,
                text: "Second",
                createdAt: createdAt.addingTimeInterval(1),
                isNewConversation: false
            )
        )

        let requestID = UUID()
        let responseID = UUID()
        _ = try await facet.submit(
            ServerBackedMessageSubmitRequest(
                provider: provider,
                conversationID: conversationID,
                requestID: requestID,
                responseID: responseID,
                items: [
                    .init(text: "First", id: firstMessageID),
                    .init(text: "Second", id: secondMessageID)
                ],
                model: "gpt",
                params: nil
            )
        )

        let commands = await inferenceRecorder.waitForCommands(count: 1)
        XCTAssertEqual(commands.count, 1)
        XCTAssertEqual(commands.first?.request.items.map(\.id), [firstMessageID, secondMessageID])
        XCTAssertEqual(commands.first?.request.replyToMessageID, secondMessageID)
    }

    func testSubmitFetchesSessionForEachRequest() async throws {
        let storage = try Storage.makeInMemoryTestStorage()
        let storageClient = StorageClient.live(storage: storage)
        let conversationsClient = ConversationsClient.live(storageClient: storageClient)
        let provider = makeServerBackedSnapshot()

        var firstSession = makeSessionState(provider: provider)
        firstSession.inventory = [.llmModel(id: "first")]
        var secondSession = makeSessionState(provider: provider)
        secondSession.inventory = [.llmModel(id: "second")]
        let inferenceRecorder = InferenceSessionsRecorder(states: [firstSession, secondSession])

        let facet = ServerBackedMessageFacet(
            conversations: conversationsClient,
            messages: MessagesClient.live(repo: storage.messages),
            eventEmitter: NoopEventEmitter(),
            dateProvider: .init(now: { Date(timeIntervalSince1970: 1_700_001_200) }),
            inferenceSessions: inferenceRecorder.makeClient()
        )

        let conversationID = UUID()
        let createdAt = Date(timeIntervalSince1970: 1_700_001_300)

        try await facet.stage(
            ServerBackedMessageStageRequest(
                provider: provider,
                conversationID: conversationID,
                messageID: UUID(),
                text: "Hello",
                createdAt: createdAt,
                isNewConversation: true
            )
        )

        let firstRequestID = UUID()
        let firstResponseID = UUID()
        _ = try await facet.submit(
            ServerBackedMessageSubmitRequest(
                provider: provider,
                conversationID: conversationID,
                requestID: firstRequestID,
                responseID: firstResponseID,
                items: [.init(text: "Hi again", id: firstRequestID)],
                model: "gpt",
                params: nil
            )
        )

        try await facet.stage(
            ServerBackedMessageStageRequest(
                provider: provider,
                conversationID: conversationID,
                messageID: UUID(),
                text: "Second",
                createdAt: createdAt.addingTimeInterval(1),
                isNewConversation: false
            )
        )

        let secondRequestID = UUID()
        let secondResponseID = UUID()
        _ = try await facet.submit(
            ServerBackedMessageSubmitRequest(
                provider: provider,
                conversationID: conversationID,
                requestID: secondRequestID,
                responseID: secondResponseID,
                items: [.init(text: "Another", id: secondRequestID)],
                model: "gpt",
                params: nil
            )
        )

        let commands = await inferenceRecorder.waitForCommands(count: 2)
        XCTAssertEqual(commands.count, 2)
        XCTAssertEqual(commands.first?.sessionState.inventory.first?.id, "first")
        XCTAssertEqual(commands.last?.sessionState.inventory.first?.id, "second")
    }

    func testHandleMessageCreatedPromotesRecords() async throws {
        let storage = try Storage.makeInMemoryTestStorage()
        let storageClient = StorageClient.live(storage: storage)
        let conversationsClient = ConversationsClient.live(storageClient: storageClient)
        let facet = ServerBackedMessageFacet(
            conversations: conversationsClient,
            messages: MessagesClient.live(repo: storage.messages),
            eventEmitter: NoopEventEmitter(),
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
        let provider = makeServerBackedSnapshot()
        let sessionState = makeSessionState(provider: provider)
        let downloadRecorder = AttachmentDownloadRecorder()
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
            eventEmitter: NoopEventEmitter(),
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
        let downloadRecorder = AttachmentDownloadRecorder()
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
            eventEmitter: NoopEventEmitter()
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
            eventEmitter: NoopEventEmitter(),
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
            eventEmitter: NoopEventEmitter()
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
            eventEmitter: NoopEventEmitter(),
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

    func testInferenceCompletionEmitsRealtimeMessage() async throws {
        let storage = try Storage.makeInMemoryTestStorage()
        let storageClient = StorageClient.live(storage: storage)
        let conversationsClient = ConversationsClient.live(storageClient: storageClient)
        let provider = makeServerBackedSnapshot()
        let eventEmitter = RecordingEventEmitter()

        let sessionState = makeSessionState(provider: provider)
        let inferenceSessions = InferenceSessionsClient(
            current: { _ in sessionState },
            observeStream: { _, _ in AsyncStream { $0.finish() } },
            withSession: { _, _ in },
            runInference: { command in
                let now = Date(timeIntervalSince1970: 1_700_005_000)
                return .completed(
                    message: ConversationItemAddedEvent(
                        conversationID: command.request.conversationID,
                        messageID: UUID(),
                        seq: 1,
                        role: .assistant,
                        text: "Server response",
                        createdAt: now,
                        updatedAt: now
                    ),
                    completion: ConversationResponseCompletedEvent(
                        conversationID: command.request.conversationID,
                        responseID: command.request.responseID,
                        updatedAt: now
                    )
                )
            },
            resumeInference: { _ in
                .cancelled(
                    ConversationResponseCancelledEvent(
                        conversationID: UUID(),
                        responseID: UUID(),
                        updatedAt: Date()
                    )
                )
            },
            cancelInference: { _ in }
        )

        let facet = ServerBackedMessageFacet(
            conversations: conversationsClient,
            messages: MessagesClient.live(repo: storage.messages),
            eventEmitter: eventEmitter,
            dateProvider: .init(now: { Date(timeIntervalSince1970: 1_700_005_000) }),
            inferenceSessions: inferenceSessions
        )

        let conversationID = UUID()
        let messageID = UUID()
        let createdAt = Date(timeIntervalSince1970: 1_700_005_000)

        try await facet.stage(
            ServerBackedMessageStageRequest(
                provider: provider,
                conversationID: conversationID,
                messageID: messageID,
                text: "Hello",
                createdAt: createdAt,
                isNewConversation: true
            )
        )

        let responseID = UUID()
        _ = try await facet.submit(
            ServerBackedMessageSubmitRequest(
                provider: provider,
                conversationID: conversationID,
                requestID: messageID,
                responseID: responseID,
                items: [.init(text: "Hello", id: messageID)],
                model: "gpt",
                params: nil
            )
        )

        var attempts = 0
        while await eventEmitter.createdMessageCount() < 1, attempts < 50 {
            try await Task.sleep(nanoseconds: 20_000_000)
            attempts += 1
        }

        let createdCount = await eventEmitter.createdMessageCount()
        XCTAssertEqual(createdCount, 1)
        let records = await eventEmitter.createdMessageRecords()
        XCTAssertEqual(records.first?.conversationId, conversationID)
        XCTAssertNil(records.first?.initiating)
        XCTAssertEqual(records.first?.dto.role, .assistant)
    }

    func testCancellationLeavesConversationStateUntouched() async throws {
        let storage = try Storage.makeInMemoryTestStorage()
        let storageClient = StorageClient.live(storage: storage)
        let conversationsClient = ConversationsClient.live(storageClient: storageClient)
        let provider = makeServerBackedSnapshot()
        let sessionState = makeSessionState(provider: provider)
        let inferenceSessions = InferenceSessionsClient(
            current: { _ in sessionState },
            observeStream: { _, _ in AsyncStream { $0.finish() } },
            withSession: { _, _ in },
            runInference: { _ in throw CancellationError() },
            resumeInference: { _ in
                .cancelled(
                    ConversationResponseCancelledEvent(
                        conversationID: UUID(),
                        responseID: UUID(),
                        updatedAt: Date()
                    )
                )
            },
            cancelInference: { _ in }
        )

        let facet = ServerBackedMessageFacet(
            conversations: conversationsClient,
            messages: MessagesClient.live(repo: storage.messages),
            eventEmitter: NoopEventEmitter(),
            dateProvider: .init(now: { Date(timeIntervalSince1970: 1_700_000_300) }),
            inferenceSessions: inferenceSessions
        )

        let conversationID = UUID()
        let messageID = UUID()
        let createdAt = Date(timeIntervalSince1970: 1_700_000_300)

        try await facet.stage(
            ServerBackedMessageStageRequest(
                provider: provider,
                conversationID: conversationID,
                messageID: messageID,
                text: "Hello",
                createdAt: createdAt,
                isNewConversation: true
            )
        )

        _ = try await facet.submit(
            ServerBackedMessageSubmitRequest(
                provider: provider,
                conversationID: conversationID,
                requestID: UUID(),
                responseID: UUID(),
                items: [.init(text: "Hello", id: messageID)],
                model: "gpt",
                params: nil
            )
        )
        try await Task.sleep(nanoseconds: 20_000_000)

        let snapshot = try await storage.conversations.snapshot(conversationID)
        XCTAssertEqual(snapshot?.state, .idle)
    }

    func testSubmitSessionUnavailableLeavesConversationStateUntouched() async throws {
        let storage = try Storage.makeInMemoryTestStorage()
        let storageClient = StorageClient.live(storage: storage)
        let conversationsClient = ConversationsClient.live(storageClient: storageClient)
        let provider = makeServerBackedSnapshot()
        let inferenceSessions = InferenceSessionsClient(
            current: { _ in nil },
            observeStream: { _, _ in AsyncStream { $0.finish() } },
            withSession: { _, _ in },
            runInference: { _ in
                .cancelled(
                    ConversationResponseCancelledEvent(
                        conversationID: UUID(),
                        responseID: UUID(),
                        updatedAt: Date()
                    )
                )
            },
            resumeInference: { _ in
                .cancelled(
                    ConversationResponseCancelledEvent(
                        conversationID: UUID(),
                        responseID: UUID(),
                        updatedAt: Date()
                    )
                )
            },
            cancelInference: { _ in }
        )

        let facet = ServerBackedMessageFacet(
            conversations: conversationsClient,
            messages: MessagesClient.live(repo: storage.messages),
            eventEmitter: NoopEventEmitter(),
            inferenceSessions: inferenceSessions
        )

        let conversationID = UUID()
        let messageID = UUID()
        let createdAt = Date(timeIntervalSince1970: 1_700_001_000)

        try await facet.stage(
            ServerBackedMessageStageRequest(
                provider: provider,
                conversationID: conversationID,
                messageID: messageID,
                text: "Hello",
                createdAt: createdAt,
                isNewConversation: true
            )
        )

        do {
            _ = try await facet.submit(
                ServerBackedMessageSubmitRequest(
                    provider: provider,
                    conversationID: conversationID,
                    requestID: UUID(),
                    responseID: UUID(),
                    items: [.init(text: "Hello", id: messageID)],
                    model: "gpt",
                    params: nil
                )
            )
            XCTFail("Expected session unavailable error")
        } catch InferenceSessionsError.sessionUnavailable {
            // Expected
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        let snapshot = try await storage.conversations.snapshot(conversationID)
        XCTAssertEqual(snapshot?.state, .idle)
    }

    func testSubmitSessionNotConnectedLeavesConversationStateUntouched() async throws {
        let storage = try Storage.makeInMemoryTestStorage()
        let storageClient = StorageClient.live(storage: storage)
        let conversationsClient = ConversationsClient.live(storageClient: storageClient)
        let provider = makeServerBackedSnapshot()
        var connectingSession = makeSessionState(provider: provider)
        connectingSession.phase = .connecting
        let pendingSession = connectingSession
        let inferenceSessions = InferenceSessionsClient(
            current: { _ in pendingSession },
            observeStream: { _, _ in AsyncStream { $0.finish() } },
            withSession: { _, _ in },
            runInference: { _ in
                .cancelled(
                    ConversationResponseCancelledEvent(
                        conversationID: UUID(),
                        responseID: UUID(),
                        updatedAt: Date()
                    )
                )
            },
            resumeInference: { _ in
                .cancelled(
                    ConversationResponseCancelledEvent(
                        conversationID: UUID(),
                        responseID: UUID(),
                        updatedAt: Date()
                    )
                )
            },
            cancelInference: { _ in }
        )

        let facet = ServerBackedMessageFacet(
            conversations: conversationsClient,
            messages: MessagesClient.live(repo: storage.messages),
            eventEmitter: NoopEventEmitter(),
            inferenceSessions: inferenceSessions
        )

        let conversationID = UUID()
        let messageID = UUID()
        let createdAt = Date(timeIntervalSince1970: 1_700_001_500)

        try await facet.stage(
            ServerBackedMessageStageRequest(
                provider: provider,
                conversationID: conversationID,
                messageID: messageID,
                text: "Hello",
                createdAt: createdAt,
                isNewConversation: true
            )
        )

        do {
            _ = try await facet.submit(
                ServerBackedMessageSubmitRequest(
                    provider: provider,
                    conversationID: conversationID,
                    requestID: UUID(),
                    responseID: UUID(),
                    items: [.init(text: "Hello", id: messageID)],
                    model: "gpt",
                    params: nil
                )
            )
            XCTFail("Expected session not connected error")
        } catch InferenceSessionsError.sessionNotConnected {
            // expected
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        let snapshot = try await storage.conversations.snapshot(conversationID)
        XCTAssertEqual(snapshot?.state, .idle)
    }
}

private func makeServerBackedSnapshot(
    id: UUID = UUID(),
    label: String = "Server Provider",
    baseURL: String = "https://example.com"
) -> ProviderSnapshot {
    ProviderSnapshot(
        id: id,
        capability: .llm,
        kind: .serverBacked,
        label: label,
        baseURL: baseURL,
        authKind: .none,
        keychainRef: "",
        updatedAt: .init(timeIntervalSince1970: 1_700_000_000)
    )
}

private func makeSessionState(
    provider: ProviderSnapshot
) -> SessionState {
    SessionState(
        capability: .llm,
        provider: provider,
        phase: .connected,
        failure: nil
    )
}

private actor RecordingEventEmitter: RealtimeEventEmitting {
    struct MessageRecord: Equatable, Sendable {
        var dto: MessageDTO
        var conversationId: UUID
        var initiating: UUID?
    }

    private var createdMessages: [MessageRecord] = []

    func sendMessageIgnored(id _: UUID) async {}

    func sendMessageCreated(
        _ dto: MessageDTO,
        conversationId: UUID
    ) async throws {
        createdMessages.append(
            MessageRecord(
                dto: dto,
                conversationId: conversationId,
                initiating: nil
            )
        )
    }

    func sendMessageUpdated(
        _ dto: MessageDTO,
        conversationId: UUID
    ) async throws {
        createdMessages.append(
            MessageRecord(
                dto: dto,
                conversationId: conversationId,
                initiating: nil
            )
        )
    }

    func sendConversationStateChanged(
        _ dto: ConversationDTO
    ) async {
        _ = dto
    }

    func sendConversationDeleted(conversationId _: UUID) async {}

    func broadcastToAllConnections(
        _ event: any RealtimeEvent
    ) async {
        _ = event
    }

    func sendError(
        msg _: String,
        ws _: WebSocket?,
        conversationId _: UUID?,
        details _: [String : String]
    ) async {}

    func createdMessageCount() async -> Int {
        createdMessages.count
    }

    func createdMessageRecords() async -> [MessageRecord] {
        createdMessages
    }
}

private struct NoopEventEmitter: RealtimeEventEmitting {
    func sendMessageIgnored(id: UUID) async {}

    func sendMessageCreated(
        _ dto: MessageDTO,
        conversationId: UUID
    ) async throws {}

    func sendMessageUpdated(
        _ dto: MessageDTO,
        conversationId: UUID
    ) async throws {}

    func sendConversationStateChanged(
        _ dto: ConversationDTO
    ) async {}

    func sendConversationDeleted(conversationId: UUID) async {}

    func broadcastToAllConnections(
        _ event: any RealtimeEvent
    ) async {}

    func sendError(
        msg: String,
        ws: WebSocket?,
        conversationId _: UUID?,
        details: [String : String]
    ) async {}
}

private actor InferenceSessionsRecorder {
    private var pendingStates: [SessionState]
    private let fallbackState: SessionState?
    private var recordedCommands: [InferenceCommand] = []
    private var recordedResumeCommands: [InferenceResumeCommand] = []

    init(states: [SessionState]) {
        self.pendingStates = states
        self.fallbackState = states.last
    }

    nonisolated func makeClient() -> InferenceSessionsClient {
        let recorder = self
        return InferenceSessionsClient(
            current: { capability in
                guard capability == .llm else { return nil }
                return await recorder.nextState()
            },
            observeStream: { _, _ in AsyncStream { $0.finish() } },
            withSession: { _, _ in },
            runInference: { command in
                await recorder.record(command: command)
                return recorder.makeCancelledResult(
                    conversationID: command.request.conversationID,
                    responseID: command.request.responseID
                )
            },
            resumeInference: { command in
                await recorder.record(resume: command)
                return recorder.makeCancelledResult(
                    conversationID: command.request.conversationID,
                    responseID: command.request.responseID
                )
            },
            cancelInference: { _ in }
        )
    }

    private func nextState() -> SessionState? {
        if pendingStates.isEmpty {
            return fallbackState
        }
        return pendingStates.removeFirst()
    }

    private func record(command: InferenceCommand) {
        recordedCommands.append(command)
    }

    private func record(resume command: InferenceResumeCommand) {
        recordedResumeCommands.append(command)
    }

    nonisolated func makeCancelledResult(conversationID: UUID, responseID: UUID) -> LlmResponseResult {
        .cancelled(
            ConversationResponseCancelledEvent(
                conversationID: conversationID,
                responseID: responseID,
                updatedAt: Date()
            )
        )
    }

    var commands: [InferenceCommand] {
        get async { recordedCommands }
    }

    var resumeCommands: [InferenceResumeCommand] {
        get async { recordedResumeCommands }
    }

    func waitForCommands(
        count: Int,
        maxAttempts: Int = 50
    ) async -> [InferenceCommand] {
        var attempts = maxAttempts
        while recordedCommands.count < count && attempts > 0 {
            attempts -= 1
            await Task.yield()
        }
        return recordedCommands
    }

    func waitForResumeCommands(
        count: Int,
        maxAttempts: Int = 50
    ) async -> [InferenceResumeCommand] {
        var attempts = maxAttempts
        while recordedResumeCommands.count < count && attempts > 0 {
            attempts -= 1
            await Task.yield()
        }
        return recordedResumeCommands
    }
}

private actor AttachmentDownloadRecorder {
    struct Record: Equatable {
        let providerID: UUID
        let conversationID: UUID
        let attachmentID: UUID
    }

    private var calls: [Record] = []

    nonisolated func makeClient() -> AttachmentDownloadClient {
        let recorder = self
        return AttachmentDownloadClient { provider, conversationID, attachmentID in
            await recorder.append(
                Record(
                    providerID: provider.id,
                    conversationID: conversationID,
                    attachmentID: attachmentID
                )
            )
            return attachmentID
        }
    }

    private func append(_ record: Record) {
        calls.append(record)
    }

    func records() -> [Record] {
        calls
    }
}
