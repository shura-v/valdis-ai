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
        XCTAssertEqual(recorded.first?.responseEvent.reply_to, messageID)
        XCTAssertEqual(recorded.first?.responseEvent.response_id, responseID)
        XCTAssertEqual(recorded.first?.responseEvent.model, "gpt")
        XCTAssertNil(recorded.first?.connectionID)

        let recordedProviders = await recorder.recordedProviders
        XCTAssertEqual(recordedProviders[conversationID]?.id, provider.id)

        let snapshot = try await storage.conversations.snapshot(conversationID)
        XCTAssertEqual(snapshot?.state, .idle)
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
        XCTAssertEqual(recorded.first?.responseEvent.reply_to, secondMessageID)
        XCTAssertEqual(recorded.first?.itemsEvent.items.map(\.id), [firstMessageID, secondMessageID])
    }

    func testSubmitReacquiresSessionAfterReconnect() async throws {
        let storage = try Storage.makeInMemoryTestStorage()
        let storageClient = StorageClient.live(storage: storage)
        let conversationsClient = ConversationsClient.live(storageClient: storageClient)
        let provider = makeServerBackedSnapshot()

        let firstSession = makeSessionState(provider: provider, connectionId: UUID())
        let secondSession = makeSessionState(provider: provider, connectionId: UUID())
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
            submit: { itemsEvent, responseEvent, _ in
                _ = itemsEvent
                _ = responseEvent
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
            cancelActive: { _, _ in },
            cancelAllForConnection: { _ in },
            requiresConnection: { _ in false },
            reset: {}
        )

        let inferenceSessions = InferenceSessionsClient(
            current: { _ in nil },
            observeStream: { _, _ in AsyncStream { $0.finish() } },
            withSession: { capability, body in
                guard capability == .llm else { return }
                let lease = try await leaseQueue.nextLease()
                try await body(lease)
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
            cancelInference: { _ in },
            addBeforeDisconnectHook: { _, _ in nil },
            removeBeforeDisconnectHook: { _ in }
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
        XCTAssertEqual(stagedSessions.first??.connectionId, firstSession.connectionId)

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
        XCTAssertEqual(recordedSessions.last??.connectionId, secondSession.connectionId)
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
        let connectionId = UUID()
        let eventEmitter = RecordingEventEmitter()

        let chatClient = ChatClient(
            setConversationContext: { _, _, _ in },
            submit: { itemsEvent, responseEvent, _ in
                Task {
                    let now = Date(timeIntervalSince1970: 1_700_005_000)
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
                            conversationID: responseEvent.conversation_id,
                            responseID: responseEvent.response_id,
                            updatedAt: now
                        )
                    )
                }
            },
            cancelActive: { _, _ in },
            cancelAllForConnection: { _ in },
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
                params: nil,
                currentConnectionID: connectionId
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
        XCTAssertEqual(records.first?.initiating, connectionId)
        XCTAssertEqual(records.first?.dto.role, .assistant)
    }

    func testCancellationLeavesConversationStateUntouched() async throws {
        let storage = try Storage.makeInMemoryTestStorage()
        let storageClient = StorageClient.live(storage: storage)
        let conversationsClient = ConversationsClient.live(storageClient: storageClient)
        let provider = makeServerBackedSnapshot()

        let chatClient = ChatClient(
            setConversationContext: { _, _, _ in },
            submit: { _, _, _ in throw CancellationError() },
            cancelActive: { _, _ in },
            cancelAllForConnection: { _ in },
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

    func testDisconnectHookCancelsActiveResponses() async throws {
        let storage = try Storage.makeInMemoryTestStorage()
        let storageClient = StorageClient.live(storage: storage)
        let conversationsClient = ConversationsClient.live(storageClient: storageClient)
        let provider = makeServerBackedSnapshot()

        let cancellationRecorder = CancellationTraceRecorder()
        let handlerBox = DisconnectHandlerBox()
        let tokenRecorder = TokenRecorder()
        let connectionID = UUID()

        let chatClient = ChatClient(
            setConversationContext: { _, _, _ in },
            submit: { itemsEvent, responseEvent, _ in
                Task {
                    _ = itemsEvent
                    _ = responseEvent
                    try await Task.sleep(nanoseconds: 1_000_000_000_000)
                    return .cancelled(
                        ConversationResponseCancelledEvent(
                            conversationID: itemsEvent.conversation_id,
                            responseID: responseEvent.response_id,
                            updatedAt: Date()
                        )
                    )
                }
            },
            cancelActive: { conversationID, connectionID in
                await cancellationRecorder.record(
                    conversationId: conversationID,
                    connectionId: connectionID
                )
            },
            cancelAllForConnection: { _ in },
            requiresConnection: { _ in false },
            reset: {}
        )
        let inferenceSessions = InferenceSessionsClient(
            current: { _ in nil },
            observeStream: { _, _ in AsyncStream { continuation in continuation.finish() } },
            withSession: { _, _ in },
            runInference: { command in
                .cancelled(
                    ConversationResponseCancelledEvent(
                        conversationID: command.request.conversationID,
                        responseID: command.request.responseID,
                        updatedAt: Date()
                    )
                )
            },
            cancelInference: { _ in },
            addBeforeDisconnectHook: { capability, handler in
                XCTAssertEqual(capability, .llm)
                await handlerBox.store(handler)
                return DisconnectHookToken(
                    capability: capability,
                    connectionId: connectionID,
                    hookId: UUID()
                )
            },
            removeBeforeDisconnectHook: { token in
                await tokenRecorder.append(token)
            }
        )

        let facet = ServerBackedMessageFacet(
            conversations: conversationsClient,
            tempHistory: storageClient.tempHistory,
            chatClient: chatClient,
            eventEmitter: NoopEventEmitter(),
            dateProvider: .init(now: { Date(timeIntervalSince1970: 1_700_000_900) }),
            capabilitySessions: .noop,
            inferenceSessions: inferenceSessions
        )

        let conversationID = UUID()
        let messageID = UUID()

        try await facet.stage(
            ServerBackedMessageStageRequest(
                provider: provider,
                conversationID: conversationID,
                messageID: messageID,
                text: "Hello",
                createdAt: Date(),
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
                params: nil,
                currentConnectionID: connectionID
            )
        )

        let maybeHandler = await handlerBox.current()
        guard let handler = maybeHandler else {
            XCTFail("Expected disconnect handler")
            return
        }
        await handler()

        let cancellations = await cancellationRecorder.snapshot()
        XCTAssertFalse(cancellations.isEmpty)
        XCTAssertTrue(
            cancellations.allSatisfy { tuple in
                tuple.conversationId == nil && tuple.connectionId == connectionID
            }
        )

        let snapshot = try await storage.conversations.snapshot(conversationID)
        XCTAssertEqual(snapshot?.state, .idle)

        let removedTokens = await tokenRecorder.snapshot()
        XCTAssertFalse(removedTokens.isEmpty)
        XCTAssertEqual(removedTokens.last?.connectionId, connectionID)
    }

    func testDisconnectHookCancelsAllConversationsForConnection() async throws {
        let storage = try Storage.makeInMemoryTestStorage()
        let storageClient = StorageClient.live(storage: storage)
        let conversationsClient = ConversationsClient.live(storageClient: storageClient)
        let provider = makeServerBackedSnapshot()

        let cancellationRecorder = CancellationTraceRecorder()
        let handlerBox = DisconnectHandlerBox()
        let tokenRecorder = TokenRecorder()
        let connectionID = UUID()

        let chatClient = ChatClient(
            setConversationContext: { _, _, _ in },
            submit: { itemsEvent, responseEvent, _ in
                Task {
                    .cancelled(
                        ConversationResponseCancelledEvent(
                            conversationID: itemsEvent.conversation_id,
                            responseID: responseEvent.response_id,
                            updatedAt: Date()
                        )
                    )
                }
            },
            cancelActive: { conversationID, connectionID in
                await cancellationRecorder.record(
                    conversationId: conversationID,
                    connectionId: connectionID
                )
            },
            cancelAllForConnection: { _ in },
            requiresConnection: { _ in false },
            reset: {}
        )

        let inferenceSessions = InferenceSessionsClient(
            current: { _ in nil },
            observeStream: { _, _ in AsyncStream { continuation in continuation.finish() } },
            withSession: { _, _ in },
            runInference: { command in
                .cancelled(
                    ConversationResponseCancelledEvent(
                        conversationID: command.request.conversationID,
                        responseID: command.request.responseID,
                        updatedAt: Date()
                    )
                )
            },
            cancelInference: { _ in },
            addBeforeDisconnectHook: { capability, handler in
                XCTAssertEqual(capability, .llm)
                await handlerBox.store(handler)
                return DisconnectHookToken(
                    capability: capability,
                    connectionId: connectionID,
                    hookId: UUID()
                )
            },
            removeBeforeDisconnectHook: { token in
                await tokenRecorder.append(token)
            }
        )

        let facet = ServerBackedMessageFacet(
            conversations: conversationsClient,
            tempHistory: storageClient.tempHistory,
            chatClient: chatClient,
            eventEmitter: NoopEventEmitter(),
            dateProvider: .init(now: { Date(timeIntervalSince1970: 1_700_000_900) }),
            capabilitySessions: .noop,
            inferenceSessions: inferenceSessions
        )

        let firstConversation = UUID()
        let secondConversation = UUID()

        let firstMessageID = UUID()
        try await facet.stage(
            ServerBackedMessageStageRequest(
                provider: provider,
                conversationID: firstConversation,
                messageID: firstMessageID,
                text: "Hello",
                createdAt: Date(),
                isNewConversation: true
            )
        )

        _ = try await facet.submit(
            ServerBackedMessageSubmitRequest(
                provider: provider,
                conversationID: firstConversation,
                requestID: UUID(),
                responseID: UUID(),
                items: [.init(text: "Hello", id: firstMessageID)],
                model: "gpt",
                params: nil,
                currentConnectionID: connectionID
            )
        )

        let secondMessageID = UUID()
        try await facet.stage(
            ServerBackedMessageStageRequest(
                provider: provider,
                conversationID: secondConversation,
                messageID: secondMessageID,
                text: "Hi again",
                createdAt: Date(),
                isNewConversation: true
            )
        )

        _ = try await facet.submit(
            ServerBackedMessageSubmitRequest(
                provider: provider,
                conversationID: secondConversation,
                requestID: UUID(),
                responseID: UUID(),
                items: [.init(text: "Hi again", id: secondMessageID)],
                model: "gpt",
                params: nil,
                currentConnectionID: connectionID
            )
        )

        let maybeHandler = await handlerBox.current()
        guard let handler = maybeHandler else {
            XCTFail("Expected disconnect handler")
            return
        }
        await handler()

        let cancellations = await cancellationRecorder.snapshot()
        XCTAssertFalse(cancellations.isEmpty)
        XCTAssertTrue(
            cancellations.allSatisfy { tuple in
                tuple.conversationId == nil && tuple.connectionId == connectionID
            }
        )

        let firstSnapshot = try await storage.conversations.snapshot(firstConversation)
        XCTAssertEqual(firstSnapshot?.state, .idle)
        let secondSnapshot = try await storage.conversations.snapshot(secondConversation)
        XCTAssertEqual(secondSnapshot?.state, .idle)

        let removedTokens = await tokenRecorder.snapshot()
        XCTAssertFalse(removedTokens.isEmpty)
        XCTAssertEqual(removedTokens.last?.connectionId, connectionID)
    }

    func testSubmitSessionUnavailableLeavesConversationStateUntouched() async throws {
        let storage = try Storage.makeInMemoryTestStorage()
        let storageClient = StorageClient.live(storage: storage)
        let conversationsClient = ConversationsClient.live(storageClient: storageClient)
        let provider = makeServerBackedSnapshot()

        let chatClient = ChatClient(
            setConversationContext: { _, _, _ in },
            submit: { itemsEvent, _, _ in
                throw ChatClientError.sessionUnavailable(conversationID: itemsEvent.conversation_id)
            },
            cancelActive: { _, _ in },
            cancelAllForConnection: { _ in },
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
            submit: { itemsEvent, _, _ in
                throw ChatClientError.sessionNotConnected(conversationID: itemsEvent.conversation_id)
            },
            cancelActive: { _, _ in },
            cancelAllForConnection: { _ in },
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
    provider: ProviderSnapshot,
    connectionId: UUID = UUID()
) -> SessionState {
    SessionState(
        capability: .llm,
        connectionId: connectionId,
        provider: provider,
        phase: .connected,
        lastTransitionAt: Date(timeIntervalSince1970: 1_700_000_000),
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

    func nextLease() throws -> SessionLease<LlmSession> {
        guard states.isEmpty == false else {
            throw InferenceSessionsError.sessionUnavailable(.llm)
        }

        let state = states.removeFirst()
        return SessionLease(
            session: makeTestLlmSession(for: state),
            state: state,
            token: SessionLeaseToken(capability: .llm, connectionId: state.connectionId)
        )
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

private actor CancellationTraceRecorder {
    private(set) var calls: [(conversationId: UUID?, connectionId: UUID?)] = []

    func record(conversationId: UUID?, connectionId: UUID?) {
        calls.append((conversationId, connectionId))
    }

    func snapshot() -> [(conversationId: UUID?, connectionId: UUID?)] {
        calls
    }
}

private actor DisconnectHandlerBox {
    private var handler: (@Sendable () async -> Void)?

    func store(_ handler: @escaping @Sendable () async -> Void) {
        self.handler = handler
    }

    func current() -> (@Sendable () async -> Void)? {
        handler
    }
}

private actor TokenRecorder {
    private var tokens: [DisconnectHookToken] = []

    func append(_ token: DisconnectHookToken) {
        tokens.append(token)
    }

    func snapshot() -> [DisconnectHookToken] {
        tokens
    }
}

private actor RecordingEventEmitter: RealtimeEventEmitting {
    struct MessageRecord: Equatable, Sendable {
        var dto: MessageDTO
        var conversationId: UUID
        var initiating: UUID?
    }

    private var createdMessages: [MessageRecord] = []

    func sendMessageIgnored(id _: UUID, connectionId _: UUID) async {}

    func sendMessageCreated(
        _ dto: MessageDTO,
        conversationId: UUID,
        initiating: UUID?
    ) async throws {
        createdMessages.append(
            MessageRecord(
                dto: dto,
                conversationId: conversationId,
                initiating: initiating
            )
        )
    }

    func sendMessageUpdated(
        _ dto: MessageDTO,
        conversationId: UUID,
        initiating: UUID?
    ) async throws {
        createdMessages.append(
            MessageRecord(
                dto: dto,
                conversationId: conversationId,
                initiating: initiating
            )
        )
    }

    func sendConversationStateChanged(
        _ dto: ConversationDTO,
        excluding _: UUID?
    ) async {
        _ = dto
    }

    func broadcastToAllConnections(
        _ event: any RealtimeEvent,
        excluding _: UUID?
    ) async {
        _ = event
    }

    func sendError(
        msg _: String,
        ws _: WebSocket?,
        connectionId _: UUID?,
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
    func sendMessageIgnored(id: UUID, connectionId: UUID) async {}

    func sendMessageCreated(
        _ dto: MessageDTO,
        conversationId: UUID,
        initiating: UUID?
    ) async throws {}

    func sendMessageUpdated(
        _ dto: MessageDTO,
        conversationId: UUID,
        initiating: UUID?
    ) async throws {}

    func sendConversationStateChanged(
        _ dto: ConversationDTO,
        excluding: UUID?
    ) async {}

    func broadcastToAllConnections(
        _ event: any RealtimeEvent,
        excluding: UUID?
    ) async {}

    func sendError(
        msg: String,
        ws: WebSocket?,
        connectionId: UUID?,
        details: [String : String]
    ) async {}
}

private actor ChatClientRecorder {
    struct Submission {
        var itemsEvent: ConversationItemsCreateEvent
        var responseEvent: ConversationResponseCreateEvent
        var connectionID: UUID?
    }

    private var submissions: [Submission] = []
    private var providers: [UUID: ProviderSnapshot] = [:]

    nonisolated func makeClient() -> ChatClient {
        let recorder = self
        return ChatClient(
            setConversationContext: { conversationID, provider, _ in
                await recorder.store(provider: provider, for: conversationID)
            },
            submit: { itemsEvent, responseEvent, connectionID in
                await recorder.record(
                    itemsEvent: itemsEvent,
                    responseEvent: responseEvent,
                    connectionID: connectionID
                )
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
            cancelActive: { _, _ in },
            cancelAllForConnection: { _ in },
            requiresConnection: { _ in false },
            reset: {}
        )
    }

    func store(provider: ProviderSnapshot, for conversationID: UUID) {
        providers[conversationID] = provider
    }

    func record(
        itemsEvent: ConversationItemsCreateEvent,
        responseEvent: ConversationResponseCreateEvent,
        connectionID: UUID?
    ) {
        submissions.append(
            Submission(
                itemsEvent: itemsEvent,
                responseEvent: responseEvent,
                connectionID: connectionID
            )
        )
    }

    var recorded: [Submission] {
        get async { submissions }
    }

    var recordedProviders: [UUID: ProviderSnapshot] {
        get async { providers }
    }
}
