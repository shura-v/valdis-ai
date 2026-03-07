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
        let resumeCommands = await inferenceRecorder.waitForResumeCommands(count: 1)
        XCTAssertEqual(resumeCommands.count, 1)
        XCTAssertEqual(resumeCommands.first?.request.conversationID, conversationID)
        XCTAssertEqual(resumeCommands.first?.request.requestID, resumeRequest.requestID)
        XCTAssertEqual(resumeCommands.first?.request.responseID, resumeRequest.responseID)
    }

    func testResumeFetchesSessionForEachRequest() async throws {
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

        try await facet.resumeResponse(
            ServerBackedResponseResumeRequest(
                provider: provider,
                conversationID: conversationID,
                requestID: UUID(),
                responseID: UUID(),
                model: "gpt",
                params: nil,
                replyTo: nil
            )
        )

        try await facet.resumeResponse(
            ServerBackedResponseResumeRequest(
                provider: provider,
                conversationID: conversationID,
                requestID: UUID(),
                responseID: UUID(),
                model: "gpt",
                params: nil,
                replyTo: nil
            )
        )

        let resumeCommands = await inferenceRecorder.waitForResumeCommands(count: 2)
        XCTAssertEqual(resumeCommands.count, 2)
        XCTAssertEqual(resumeCommands.first?.sessionState.inventory.first?.id, "first")
        XCTAssertEqual(resumeCommands.last?.sessionState.inventory.first?.id, "second")
    }
}
