import SwiftData
import Vapor
import XCTest
@testable import Valdis

final class ServerBackedMessageFacetTests: XCTestCase {
    func testStageCreatesTempAndDurableConversation() async throws {
        let storage = try Storage.makeInMemoryTestStorage()
        let storageClient = StorageClient.live(storage: storage)
        let conversationsClient = ConversationsClient.live(storageClient: storageClient)
        let recorder = ChatClientRecorder()
        let chatClient = recorder.makeClient()
        let facet = ServerBackedMessageFacet(
            conversations: conversationsClient,
            tempHistory: storageClient.tempHistory,
            chatClient: chatClient,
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

        let tempConversations = try await storage.tempConversations.listOrderedByActivity()
        XCTAssertTrue(tempConversations.contains { $0.id == conversationID })

        let tempMessage = try await fetchTempMessage(id: messageID, storage: storage)
        XCTAssertEqual(tempMessage?.id, messageID)
        XCTAssertEqual(tempMessage?.text, "Hello")
        XCTAssertEqual(tempMessage?.isAcknowledged, false)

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

    func testSubmitDispatchesThroughChatClient() async throws {
        let storage = try Storage.makeInMemoryTestStorage()
        let storageClient = StorageClient.live(storage: storage)
        let conversationsClient = ConversationsClient.live(storageClient: storageClient)
        let recorder = ChatClientRecorder()
        let chatClient = recorder.makeClient()
        let facet = ServerBackedMessageFacet(
            conversations: conversationsClient,
            tempHistory: storageClient.tempHistory,
            chatClient: chatClient,
            eventEmitter: NoopEventEmitter(),
            dateProvider: .init(now: { Date(timeIntervalSince1970: 1_700_000_000) })
        )

        let conversationID = UUID()
        let provider = makeServerBackedSnapshot()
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

        let recorded = await recorder.recorded
        XCTAssertEqual(recorded.count, 1)
        XCTAssertEqual(recorded.first?.itemsEvent.conversation_id, conversationID)
        XCTAssertEqual(recorded.first?.itemsEvent.items.first?.id, messageID)
        XCTAssertEqual(recorded.first?.itemsEvent.request_id, messageID)
        XCTAssertNil(recorded.first?.responseEnvelope?.reply_to)
        XCTAssertEqual(recorded.first?.responseEnvelope?.response_id, responseID)
        XCTAssertEqual(recorded.first?.responseEnvelope?.model, "gpt")

        let recordedProviders = await recorder.recordedProviders
        XCTAssertEqual(recordedProviders[conversationID]?.id, provider.id)

        let snapshot = try await storage.conversations.snapshot(conversationID)
        XCTAssertEqual(snapshot?.state, .idle)
    }

    func testResumeResponseDispatchesThroughChatClient() async throws {
        let storage = try Storage.makeInMemoryTestStorage()
        let storageClient = StorageClient.live(storage: storage)
        let conversationsClient = ConversationsClient.live(storageClient: storageClient)
        let recorder = ChatClientRecorder()
        let chatClient = recorder.makeClient()
        let facet = ServerBackedMessageFacet(
            conversations: conversationsClient,
            tempHistory: storageClient.tempHistory,
            chatClient: chatClient,
            eventEmitter: NoopEventEmitter(),
            dateProvider: .init(now: { Date(timeIntervalSince1970: 1_700_000_200) })
        )

        let conversationID = UUID()
        let provider = makeServerBackedSnapshot()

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
        let recorded = await recorder.recordedResumes
        XCTAssertEqual(recorded.count, 1)
        XCTAssertEqual(recorded.first?.conversation_id, conversationID)
        XCTAssertEqual(recorded.first?.request_id, resumeRequest.requestID)
        XCTAssertEqual(recorded.first?.response_id, resumeRequest.responseID)
    }

    func testSubmitAnchorsResponseToNewestBufferedMessage() async throws {
        let storage = try Storage.makeInMemoryTestStorage()
        let storageClient = StorageClient.live(storage: storage)
        let conversationsClient = ConversationsClient.live(storageClient: storageClient)
        let recorder = ChatClientRecorder()
        let chatClient = recorder.makeClient()
        let facet = ServerBackedMessageFacet(
            conversations: conversationsClient,
            tempHistory: storageClient.tempHistory,
            chatClient: chatClient,
            eventEmitter: NoopEventEmitter(),
            dateProvider: .init(now: { Date(timeIntervalSince1970: 1_700_000_500) })
        )

        let conversationID = UUID()
        let provider = makeServerBackedSnapshot()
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

        let recorded = await recorder.recorded
        XCTAssertEqual(recorded.count, 1)
        XCTAssertNil(recorded.first?.responseEnvelope?.reply_to)
        XCTAssertEqual(recorded.first?.itemsEvent.items.map(\.id), [firstMessageID, secondMessageID])
    }

    func testSubmitReacquiresSessionAfterReconnect() async throws {
        let storage = try Storage.makeInMemoryTestStorage()
        let storageClient = StorageClient.live(storage: storage)
        let conversationsClient = ConversationsClient.live(storageClient: storageClient)
        let provider = makeServerBackedSnapshot()

        let firstSession = makeSessionState(provider: provider)
        let secondSession = makeSessionState(provider: provider)
        let leaseQueue = SessionLeaseQueue(states: [firstSession, secondSession])
        let contextRecorder = SessionContextRecorder()

        let chatClient = ChatClient(
            setConversationContext: { conversationID, provider, session in
                await contextRecorder.record(
                    conversationID: conversationID,
                    provider: provider,
                    session: session
                )
            },
            submit: { itemsEvent in
                _ = itemsEvent
                let responseID = itemsEvent.create_response?.response_id ?? UUID()
                return Task {
                    .cancelled(
                        ConversationResponseCancelledEvent(
                            conversationID: itemsEvent.conversation_id,
                            responseID: responseID,
                            updatedAt: Date()
                        )
                    )
                }
            },
            resume: { responseEvent in
                Task {
                    .cancelled(
                        ConversationResponseCancelledEvent(
                            conversationID: responseEvent.conversation_id,
                            responseID: responseEvent.response_id,
                            updatedAt: Date()
                        )
                    )
                }
            },
            cancelActive: { _ in },
            requiresConnection: { _ in false },
            reset: {}
        )

        let inferenceSessions = InferenceSessionsClient(
            current: { _ in nil },
            observeStream: { _, _ in AsyncStream { $0.finish() } },
            withSession: { capability, body in
                guard capability == .llm else { return }
                let (session, state) = try await leaseQueue.nextSession()
                try await body(session, state)
            },
        runInference: { command in
            .cancelled(
                ConversationResponseCancelledEvent(
                    conversationID: command.request.conversationID,
                    responseID: command.request.responseID,
                    updatedAt: Date()
                )
            )
        },
        resumeInference: { command in
            .cancelled(
                ConversationResponseCancelledEvent(
                    conversationID: command.request.conversationID,
                    responseID: command.request.responseID,
                    updatedAt: Date()
                )
            )
        },
        cancelInference: { _ in }
    )

        let facet = ServerBackedMessageFacet(
            conversations: conversationsClient,
            tempHistory: storageClient.tempHistory,
            chatClient: chatClient,
            eventEmitter: NoopEventEmitter(),
            dateProvider: .init(now: { Date(timeIntervalSince1970: 1_700_001_200) }),
            inferenceSessions: inferenceSessions
        )

        let conversationID = UUID()
        let createdAt = Date(timeIntervalSince1970: 1_700_001_300)
        let stagedMessageID = UUID()

        try await facet.stage(
            ServerBackedMessageStageRequest(
                provider: provider,
                conversationID: conversationID,
                messageID: stagedMessageID,
                text: "Hello",
                createdAt: createdAt,
                isNewConversation: true
            )
        )

        let stagedSessions = await contextRecorder.sessions(for: conversationID)
        XCTAssertEqual(stagedSessions.count, 1)
        XCTAssertEqual(stagedSessions.first??.provider?.id, firstSession.provider?.id)

        let requestID = UUID()
        let responseID = UUID()
        _ = try await facet.submit(
            ServerBackedMessageSubmitRequest(
                provider: provider,
                conversationID: conversationID,
                requestID: requestID,
                responseID: responseID,
                items: [.init(text: "Hi again", id: requestID)],
                model: "gpt",
                params: nil
            )
        )

        let recordedSessions = await contextRecorder.sessions(for: conversationID)
        XCTAssertEqual(recordedSessions.count, 2)
        XCTAssertEqual(recordedSessions.last??.provider?.id, secondSession.provider?.id)
    }

    func testHandleMessageCreatedPromotesRecords() async throws {
        let storage = try Storage.makeInMemoryTestStorage()
        let storageClient = StorageClient.live(storage: storage)
        let conversationsClient = ConversationsClient.live(storageClient: storageClient)
        let recorder = ChatClientRecorder()
        let chatClient = recorder.makeClient()
        let facet = ServerBackedMessageFacet(
            conversations: conversationsClient,
            tempHistory: storageClient.tempHistory,
            chatClient: chatClient,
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

        let tempExists = try await fetchTempMessage(id: event.messageID, storage: storage)
        XCTAssertNil(tempExists)

        let activity = try await storage.conversations.snapshot(conversationID)
        XCTAssertEqual(activity?.lastActivityAt, event.updatedAt)
    }

    func testHandleMessageUpdatedPromotesRecords() async throws {
        let storage = try Storage.makeInMemoryTestStorage()
        let storageClient = StorageClient.live(storage: storage)
        let conversationsClient = ConversationsClient.live(storageClient: storageClient)
        let recorder = ChatClientRecorder()
        let chatClient = recorder.makeClient()
        let facet = ServerBackedMessageFacet(
            conversations: conversationsClient,
            tempHistory: storageClient.tempHistory,
            chatClient: chatClient,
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
            updatedAt: Date(timeIntervalSince1970: 1_700_000_100)
        )
        try await storage.messages.upsert(original)

        let updatedAt = Date(timeIntervalSince1970: 1_700_000_300)
        let updatedEvent = ConversationItemUpdatedEvent(
            conversation_id: conversationID,
            message: MessageDTO(
                id: messageID,
                conversation_id: conversationID,
                seq: 1,
                is_deleted: false,
                role: .assistant,
                text: "Updated text",
                created_at: original.createdAt,
                updated_at: updatedAt
            )
        )

        await facet.handleMessageUpdated(updatedEvent)

        let durableMessage = try await storage.messages.getSnapshot(messageID)
        XCTAssertEqual(durableMessage?.text, "Updated text")
        XCTAssertEqual(durableMessage?.updatedAt, updatedAt)

        let activity = try await storage.conversations.snapshot(conversationID)
        XCTAssertEqual(activity?.lastActivityAt, updatedAt)
    }

    func testLateUserPromotionKeepsAssistantAsLatest() async throws {
        let storage = try Storage.makeInMemoryTestStorage()
        let storageClient = StorageClient.live(storage: storage)
        let conversationsClient = ConversationsClient.live(storageClient: storageClient)
        let facet = ServerBackedMessageFacet(
            conversations: conversationsClient,
            tempHistory: storageClient.tempHistory,
            chatClient: .testValue,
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

        let chatClient = ChatClient(
            setConversationContext: { _, _, _ in },
            submit: { itemsEvent in
                Task {
                    let now = Date(timeIntervalSince1970: 1_700_005_000)
                    let responseID = itemsEvent.create_response?.response_id ?? UUID()
                    return .completed(
                        message: ConversationItemAddedEvent(
                            conversationID: itemsEvent.conversation_id,
                            messageID: UUID(),
                            seq: 1,
                            role: .assistant,
                            text: "Server response",
                            createdAt: now,
                            updatedAt: now
                        ),
                        completion: ConversationResponseCompletedEvent(
                            conversationID: itemsEvent.conversation_id,
                            responseID: responseID,
                            updatedAt: now
                        )
                    )
                }
            },
            resume: { _ in
                Task {
                    .cancelled(
                        ConversationResponseCancelledEvent(
                            conversationID: UUID(),
                            responseID: UUID(),
                            updatedAt: Date()
                        )
                    )
                }
            },
            cancelActive: { _ in },
            requiresConnection: { _ in false },
            reset: {}
        )

        let facet = ServerBackedMessageFacet(
            conversations: conversationsClient,
            tempHistory: storageClient.tempHistory,
            chatClient: chatClient,
            eventEmitter: eventEmitter,
            dateProvider: .init(now: { Date(timeIntervalSince1970: 1_700_005_000) })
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

        let chatClient = ChatClient(
            setConversationContext: { _, _, _ in },
            submit: { _ in throw CancellationError() },
            resume: { _ in
                Task {
                    .cancelled(
                        ConversationResponseCancelledEvent(
                            conversationID: UUID(),
                            responseID: UUID(),
                            updatedAt: Date()
                        )
                    )
                }
            },
            cancelActive: { _ in },
            requiresConnection: { _ in false },
            reset: {}
        )

        let facet = ServerBackedMessageFacet(
            conversations: conversationsClient,
            tempHistory: storageClient.tempHistory,
            chatClient: chatClient,
            eventEmitter: NoopEventEmitter(),
            dateProvider: .init(now: { Date(timeIntervalSince1970: 1_700_000_300) })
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
            XCTFail("Expected cancellation")
        } catch is CancellationError {
            // expected
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        let snapshot = try await storage.conversations.snapshot(conversationID)
        XCTAssertEqual(snapshot?.state, .idle)
    }

    func testSubmitSessionUnavailableLeavesConversationStateUntouched() async throws {
        let storage = try Storage.makeInMemoryTestStorage()
        let storageClient = StorageClient.live(storage: storage)
        let conversationsClient = ConversationsClient.live(storageClient: storageClient)
        let provider = makeServerBackedSnapshot()

        let chatClient = ChatClient(
            setConversationContext: { _, _, _ in },
            submit: { itemsEvent in
                throw ChatClientError.sessionUnavailable(conversationID: itemsEvent.conversation_id)
            },
            resume: { _ in
                Task {
                    .cancelled(
                        ConversationResponseCancelledEvent(
                            conversationID: UUID(),
                            responseID: UUID(),
                            updatedAt: Date()
                        )
                    )
                }
            },
            cancelActive: { _ in },
            requiresConnection: { _ in true },
            reset: {}
        )

        let facet = ServerBackedMessageFacet(
            conversations: conversationsClient,
            tempHistory: storageClient.tempHistory,
            chatClient: chatClient,
            eventEmitter: NoopEventEmitter()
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
        } catch ChatClientError.sessionUnavailable {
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

        let chatClient = ChatClient(
            setConversationContext: { _, _, _ in },
            submit: { itemsEvent in
                throw ChatClientError.sessionNotConnected(conversationID: itemsEvent.conversation_id)
            },
            resume: { _ in
                Task {
                    .cancelled(
                        ConversationResponseCancelledEvent(
                            conversationID: UUID(),
                            responseID: UUID(),
                            updatedAt: Date()
                        )
                    )
                }
            },
            cancelActive: { _ in },
            requiresConnection: { _ in true },
            reset: {}
        )

        let facet = ServerBackedMessageFacet(
            conversations: conversationsClient,
            tempHistory: storageClient.tempHistory,
            chatClient: chatClient,
            eventEmitter: NoopEventEmitter()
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
        } catch ChatClientError.sessionNotConnected {
            // expected
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        let snapshot = try await storage.conversations.snapshot(conversationID)
        XCTAssertEqual(snapshot?.state, .idle)
    }
}

private func fetchTempMessage(id: UUID, storage: Valdis.Storage) async throws -> TempMessageSnapshot? {
    let context = ModelContext(storage.modelContainer)
    let fetch = FetchDescriptor<TempMessage>(predicate: #Predicate { $0.id == id })
    return try context.fetch(fetch).first?.toSnapshot()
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

private func makeTestLlmSession(for state: SessionState) -> LlmSession {
    let provider = state.provider ?? makeServerBackedSnapshot()
    return LlmSession(
        snapshot: provider,
        capability: TestServerFacetLlmCapability(),
        policy: SessionPolicy()
    )
}

private actor SessionLeaseQueue {
    private var states: [SessionState]

    init(states: [SessionState]) {
        self.states = states
    }

    func nextSession() throws -> (LlmSession, SessionState) {
        guard states.isEmpty == false else {
            throw InferenceSessionsError.sessionUnavailable(.llm)
        }

        let state = states.removeFirst()
        return (makeTestLlmSession(for: state), state)
    }
}

private actor SessionContextRecorder {
    private var sessions: [UUID: [SessionState?]] = [:]

    func record(
        conversationID: UUID,
        provider: ProviderSnapshot,
        session: SessionState?
    ) {
        _ = provider
        sessions[conversationID, default: []].append(session)
    }

    func sessions(for conversationID: UUID) -> [SessionState?] {
        sessions[conversationID] ?? []
    }
}

private struct TestServerFacetLlmCapability: LlmCapability {
    var modelProvisioning: ModelProvisioning? { nil }
    var conversationsFacet: LlmConversationsFacet? { nil }

    func listModels(_ request: LlmModelListRequest) async throws -> [String] {
        _ = request
        return []
    }

    func createResponse(_ request: LlmInferenceRequest) async throws -> LlmResponseResult {
        _ = request
        throw CancellationError()
    }

    func cancelResponse(_ cancellation: LlmResponseCancellation) async throws {
        _ = cancellation
    }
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

private actor ChatClientRecorder {
    struct Submission {
        var itemsEvent: ConversationItemsCreateEvent
        var responseEnvelope: ConversationItemsCreateEvent.ResponseEnvelope?
    }

    private var submissions: [Submission] = []
    private var resumeEvents: [ConversationResponseCreateEvent] = []
    private var providers: [UUID: ProviderSnapshot] = [:]

    nonisolated func makeClient() -> ChatClient {
        let recorder = self
        return ChatClient(
            setConversationContext: { conversationID, provider, _ in
                await recorder.store(provider: provider, for: conversationID)
            },
            submit: { itemsEvent in
                await recorder.record(itemsEvent: itemsEvent)
                let responseID = itemsEvent.create_response?.response_id ?? UUID()
                return Task {
                    .cancelled(
                        ConversationResponseCancelledEvent(
                            conversationID: itemsEvent.conversation_id,
                            responseID: responseID,
                            updatedAt: Date()
                        )
                    )
                }
            },
            resume: { responseEvent in
                await recorder.record(resume: responseEvent)
                return Task {
                    .cancelled(
                        ConversationResponseCancelledEvent(
                            conversationID: responseEvent.conversation_id,
                            responseID: responseEvent.response_id,
                            updatedAt: Date()
                        )
                    )
                }
            },
            cancelActive: { _ in },
            requiresConnection: { _ in false },
            reset: {}
        )
    }

    func store(provider: ProviderSnapshot, for conversationID: UUID) {
        providers[conversationID] = provider
    }

    func record(itemsEvent: ConversationItemsCreateEvent) {
        submissions.append(
            Submission(
                itemsEvent: itemsEvent,
                responseEnvelope: itemsEvent.create_response
            )
        )
    }

    func record(resume event: ConversationResponseCreateEvent) {
        resumeEvents.append(event)
    }

    var recorded: [Submission] {
        get async { submissions }
    }

    var recordedResumes: [ConversationResponseCreateEvent] {
        get async { resumeEvents }
    }

    var recordedProviders: [UUID: ProviderSnapshot] {
        get async { providers }
    }
}
