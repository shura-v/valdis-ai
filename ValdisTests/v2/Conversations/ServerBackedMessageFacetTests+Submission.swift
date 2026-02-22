import Vapor
import XCTest
@testable import Valdis

extension ServerBackedMessageFacetTests {
    func testStageCreatesDurableConversationWithoutTempConversation() async throws {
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
        let provider = makeServerBackedFacetSnapshot()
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
        let provider = makeServerBackedFacetSnapshot()
        let sessionState = makeServerBackedFacetSessionState(provider: provider)
        let inferenceRecorder = ServerBackedFacetInferenceSessionsRecorder(states: [sessionState])
        let inferenceSessions = inferenceRecorder.makeClient()
        let facet = ServerBackedMessageFacet(
            conversations: conversationsClient,
            messages: MessagesClient.live(repo: storage.messages),
            eventEmitter: ServerBackedFacetNoopEventEmitter(),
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
        let provider = makeServerBackedFacetSnapshot()
        let sessionState = makeServerBackedFacetSessionState(provider: provider)
        let inferenceRecorder = ServerBackedFacetInferenceSessionsRecorder(states: [sessionState])
        let facet = ServerBackedMessageFacet(
            conversations: conversationsClient,
            messages: MessagesClient.live(repo: storage.messages),
            eventEmitter: ServerBackedFacetNoopEventEmitter(),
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
        let provider = makeServerBackedFacetSnapshot()
        let sessionState = makeServerBackedFacetSessionState(provider: provider)
        let inferenceRecorder = ServerBackedFacetInferenceSessionsRecorder(states: [sessionState])
        let facet = ServerBackedMessageFacet(
            conversations: conversationsClient,
            messages: MessagesClient.live(repo: storage.messages),
            eventEmitter: ServerBackedFacetNoopEventEmitter(),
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
        let provider = makeServerBackedFacetSnapshot()

        var firstSession = makeServerBackedFacetSessionState(provider: provider)
        firstSession.inventory = [.llmModel(id: "first")]
        var secondSession = makeServerBackedFacetSessionState(provider: provider)
        secondSession.inventory = [.llmModel(id: "second")]
        let inferenceRecorder = ServerBackedFacetInferenceSessionsRecorder(states: [firstSession, secondSession])

        let facet = ServerBackedMessageFacet(
            conversations: conversationsClient,
            messages: MessagesClient.live(repo: storage.messages),
            eventEmitter: ServerBackedFacetNoopEventEmitter(),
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

}
