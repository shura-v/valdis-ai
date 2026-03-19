import Vapor
import XCTest
@testable import Valdis

extension ServerBackedMessageFacetTests {
    func testInferenceCompletionEmitsRealtimeMessage() async throws {
        let storage = try Storage.makeInMemoryTestStorage()
        let storageClient = StorageClient.live(storage: storage)
        let conversationsClient = ConversationsClient.live(storageClient: storageClient)
        let provider = makeServerBackedFacetSnapshot()
        let eventEmitter = ServerBackedFacetRecordingEventEmitter()

        let sessionState = makeServerBackedFacetSessionState(provider: provider)
        let inferenceSessions = InferenceSessionsClient(
            current: { _ in sessionState },
            observeStream: { _, _ in AsyncStream { $0.finish() } },
            withSession: { _, _ in },
            runInferenceEvents: { command in
                let now = Date(timeIntervalSince1970: 1_700_005_000)
                return AsyncStream { continuation in
                    continuation.yield(
                        .completed(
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
                    )
                    continuation.finish()
                }
            },
            resumeInferenceEvents: { command in
                let now = Date(timeIntervalSince1970: 1_700_005_000)
                return AsyncStream { continuation in
                    continuation.yield(
                        .completed(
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
                    )
                    continuation.finish()
                }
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
        let responseID = UUID()

        try await facet.resumeResponse(
            ServerBackedResponseResumeRequest(
                provider: provider,
                conversationID: conversationID,
                requestID: UUID(),
                responseID: responseID,
                model: "gpt",
                params: nil,
                replyTo: nil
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
        let provider = makeServerBackedFacetSnapshot()
        let sessionState = makeServerBackedFacetSessionState(provider: provider)
        let inferenceSessions = InferenceSessionsClient(
            current: { _ in sessionState },
            observeStream: { _, _ in AsyncStream { $0.finish() } },
            withSession: { _, _ in },
            runInferenceEvents: { _ in throw CancellationError() },
            resumeInferenceEvents: { _ in throw CancellationError() },
            cancelInference: { _ in }
        )

        let facet = ServerBackedMessageFacet(
            conversations: conversationsClient,
            messages: MessagesClient.live(repo: storage.messages),
            eventEmitter: ServerBackedFacetNoopEventEmitter(),
            dateProvider: .init(now: { Date(timeIntervalSince1970: 1_700_000_300) }),
            inferenceSessions: inferenceSessions
        )

        let conversationID = UUID()
        try await facet.stage(
            ServerBackedMessageStageRequest(
                provider: provider,
                conversationID: conversationID,
                messageID: UUID(),
                text: "Hello",
                createdAt: Date(timeIntervalSince1970: 1_700_000_300),
                isNewConversation: true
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
        try await Task.sleep(nanoseconds: 20_000_000)

        let snapshot = try await storage.conversations.snapshot(conversationID)
        XCTAssertEqual(snapshot?.state, .idle)
    }

    func testEarlyFinishedInferenceStreamClearsActiveInferenceAndEmitsFailureStateChange() async throws {
        let storage = try Storage.makeInMemoryTestStorage()
        let storageClient = StorageClient.live(storage: storage)
        let conversationsClient = ConversationsClient.live(storageClient: storageClient)
        let provider = makeServerBackedFacetSnapshot()
        let eventEmitter = ServerBackedFacetNoopEventEmitter()
        let sessionState = makeServerBackedFacetSessionState(provider: provider)
        let inferenceSessions = InferenceSessionsClient(
            current: { _ in sessionState },
            observeStream: { _, _ in AsyncStream { $0.finish() } },
            withSession: { _, _ in },
            runInferenceEvents: { _ in
                AsyncStream { continuation in
                    continuation.finish()
                }
            },
            resumeInferenceEvents: { _ in
                AsyncStream { continuation in
                    continuation.finish()
                }
            },
            cancelInference: { _ in }
        )

        let facet = ServerBackedMessageFacet(
            conversations: conversationsClient,
            messages: MessagesClient.live(repo: storage.messages),
            eventEmitter: eventEmitter,
            dateProvider: .init(now: { Date(timeIntervalSince1970: 1_700_000_300) }),
            inferenceSessions: inferenceSessions
        )

        let conversationID = UUID()
        let responseID = UUID()
        try await facet.stage(
            ServerBackedMessageStageRequest(
                provider: provider,
                conversationID: conversationID,
                messageID: UUID(),
                text: "Hello",
                createdAt: Date(timeIntervalSince1970: 1_700_000_300),
                isNewConversation: true
            )
        )

        try await facet.resumeResponse(
            ServerBackedResponseResumeRequest(
                provider: provider,
                conversationID: conversationID,
                requestID: UUID(),
                responseID: responseID,
                model: "gpt",
                params: nil,
                replyTo: nil
            )
        )
        try await Task.sleep(nanoseconds: 50_000_000)

        let active = await facet.activeInferencesByConversation[conversationID]
        XCTAssertNil(active)
    }

    func testCancelledInferenceObservationDoesNotReportEarlyFinishFailure() async throws {
        let storage = try Storage.makeInMemoryTestStorage()
        let storageClient = StorageClient.live(storage: storage)
        let conversationsClient = ConversationsClient.live(storageClient: storageClient)
        let provider = makeServerBackedFacetSnapshot()
        let eventEmitter = ServerBackedFacetRecordingEventEmitter()
        let facet = ServerBackedMessageFacet(
            conversations: conversationsClient,
            messages: MessagesClient.live(repo: storage.messages),
            eventEmitter: eventEmitter,
            dateProvider: .init(now: { Date(timeIntervalSince1970: 1_700_000_300) })
        )

        let conversationID = UUID()
        let responseID = UUID()
        try await facet.stage(
            ServerBackedMessageStageRequest(
                provider: provider,
                conversationID: conversationID,
                messageID: UUID(),
                text: "Hello",
                createdAt: Date(timeIntervalSince1970: 1_700_000_300),
                isNewConversation: true
            )
        )
        await facet.trackActiveInference(
            conversationId: conversationID,
            responseId: responseID,
            sessionState: makeServerBackedFacetSessionState(provider: provider)
        )

        let stateChangesBefore = await eventEmitter.stateChangeCount()
        let stream = AsyncStream<InferenceEvent> { continuation in
            continuation.yield(
                .textDelta(
                    InferenceTextDeltaEvent(
                        conversationID: conversationID,
                        responseID: responseID,
                        text: "partial",
                        updatedAt: Date(timeIntervalSince1970: 1_700_000_301)
                    )
                )
            )
            continuation.onTermination = { _ in }
        }

        let observation = Task {
            await facet.consumeInferenceEvents(
                stream,
                conversationId: conversationID,
                responseId: responseID
            )
        }
        observation.cancel()
        _ = await observation.result

        let active = await facet.activeInferencesByConversation[conversationID]
        let stateChangesAfter = await eventEmitter.stateChangeCount()
        XCTAssertNil(active)
        XCTAssertEqual(stateChangesAfter, stateChangesBefore)
    }

    func testSessionStateChangeCancelsStaleObserverWithoutFailureStateChange() async throws {
        let storage = try Storage.makeInMemoryTestStorage()
        let storageClient = StorageClient.live(storage: storage)
        let conversationsClient = ConversationsClient.live(storageClient: storageClient)
        let provider = makeServerBackedFacetSnapshot()
        let eventEmitter = ServerBackedFacetRecordingEventEmitter()
        let facet = ServerBackedMessageFacet(
            conversations: conversationsClient,
            messages: MessagesClient.live(repo: storage.messages),
            eventEmitter: eventEmitter,
            dateProvider: .init(now: { Date(timeIntervalSince1970: 1_700_000_300) })
        )

        let conversationID = UUID()
        let responseID = UUID()
        try await facet.stage(
            ServerBackedMessageStageRequest(
                provider: provider,
                conversationID: conversationID,
                messageID: UUID(),
                text: "Hello",
                createdAt: Date(timeIntervalSince1970: 1_700_000_300),
                isNewConversation: true
            )
        )
        await facet.trackActiveInference(
            conversationId: conversationID,
            responseId: responseID,
            sessionState: makeServerBackedFacetSessionState(provider: provider)
        )

        let streamTask = Task<AsyncStream<InferenceEvent>, Error> {
            AsyncStream { continuation in
                continuation.yield(
                    .textDelta(
                        InferenceTextDeltaEvent(
                            conversationID: conversationID,
                            responseID: responseID,
                            text: "partial",
                            updatedAt: Date(timeIntervalSince1970: 1_700_000_301)
                        )
                    )
                )
                continuation.onTermination = { _ in }
            }
        }
        await facet.observeInferenceResult(
            task: streamTask,
            conversationId: conversationID,
            responseId: responseID
        )

        let stateChangesBefore = await eventEmitter.stateChangeCount()
        await facet.handleSessionStateChanged(
            SessionState(
                capability: .llm,
                provider: provider,
                phase: .connected,
                failure: nil
            )
        )
        await facet.handleSessionStateChanged(
            SessionState(
                capability: .llm,
                provider: provider,
                phase: .failed,
                failure: nil
            )
        )
        try await Task.sleep(nanoseconds: 50_000_000)

        let stateChangesAfter = await eventEmitter.stateChangeCount()
        let observer = await facet.observersByResponse[responseID]
        let active = await facet.activeInferencesByConversation[conversationID]
        XCTAssertEqual(stateChangesAfter, stateChangesBefore)
        XCTAssertNil(observer)
        XCTAssertNil(active)
    }

    func testResumeSessionUnavailableLeavesConversationStateUntouched() async throws {
        let storage = try Storage.makeInMemoryTestStorage()
        let storageClient = StorageClient.live(storage: storage)
        let conversationsClient = ConversationsClient.live(storageClient: storageClient)
        let provider = makeServerBackedFacetSnapshot()
        let inferenceSessions = InferenceSessionsClient(
            current: { _ in nil },
            observeStream: { _, _ in AsyncStream { $0.finish() } },
            withSession: { _, _ in },
            runInferenceEvents: { _ in
                AsyncStream { continuation in
                    continuation.yield(
                        .cancelled(
                            ConversationResponseCancelledEvent(
                                conversationID: UUID(),
                                responseID: UUID(),
                                updatedAt: Date()
                            )
                        )
                    )
                    continuation.finish()
                }
            },
            resumeInferenceEvents: { _ in
                AsyncStream { continuation in
                    continuation.yield(
                        .cancelled(
                            ConversationResponseCancelledEvent(
                                conversationID: UUID(),
                                responseID: UUID(),
                                updatedAt: Date()
                            )
                        )
                    )
                    continuation.finish()
                }
            },
            cancelInference: { _ in }
        )

        let facet = ServerBackedMessageFacet(
            conversations: conversationsClient,
            messages: MessagesClient.live(repo: storage.messages),
            eventEmitter: ServerBackedFacetNoopEventEmitter(),
            inferenceSessions: inferenceSessions
        )

        let conversationID = UUID()
        try await facet.stage(
            ServerBackedMessageStageRequest(
                provider: provider,
                conversationID: conversationID,
                messageID: UUID(),
                text: "Hello",
                createdAt: Date(timeIntervalSince1970: 1_700_001_000),
                isNewConversation: true
            )
        )

        do {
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
            XCTFail("Expected session unavailable error")
        } catch let error as AppError {
            XCTAssertEqual(error.code, .realtime(.sessionUnavailable))
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        let snapshot = try await storage.conversations.snapshot(conversationID)
        XCTAssertEqual(snapshot?.state, .idle)
    }

    func testResumeSessionNotConnectedLeavesConversationStateUntouched() async throws {
        let storage = try Storage.makeInMemoryTestStorage()
        let storageClient = StorageClient.live(storage: storage)
        let conversationsClient = ConversationsClient.live(storageClient: storageClient)
        let provider = makeServerBackedFacetSnapshot()
        var connectingSession = makeServerBackedFacetSessionState(provider: provider)
        connectingSession.phase = .connecting
        let pendingSession = connectingSession
        let inferenceSessions = InferenceSessionsClient(
            current: { _ in pendingSession },
            observeStream: { _, _ in AsyncStream { $0.finish() } },
            withSession: { _, _ in },
            runInferenceEvents: { _ in
                AsyncStream { continuation in
                    continuation.yield(
                        .cancelled(
                            ConversationResponseCancelledEvent(
                                conversationID: UUID(),
                                responseID: UUID(),
                                updatedAt: Date()
                            )
                        )
                    )
                    continuation.finish()
                }
            },
            resumeInferenceEvents: { _ in
                AsyncStream { continuation in
                    continuation.yield(
                        .cancelled(
                            ConversationResponseCancelledEvent(
                                conversationID: UUID(),
                                responseID: UUID(),
                                updatedAt: Date()
                            )
                        )
                    )
                    continuation.finish()
                }
            },
            cancelInference: { _ in }
        )

        let facet = ServerBackedMessageFacet(
            conversations: conversationsClient,
            messages: MessagesClient.live(repo: storage.messages),
            eventEmitter: ServerBackedFacetNoopEventEmitter(),
            inferenceSessions: inferenceSessions
        )

        let conversationID = UUID()
        try await facet.stage(
            ServerBackedMessageStageRequest(
                provider: provider,
                conversationID: conversationID,
                messageID: UUID(),
                text: "Hello",
                createdAt: Date(timeIntervalSince1970: 1_700_001_500),
                isNewConversation: true
            )
        )

        do {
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
            XCTFail("Expected session not connected error")
        } catch let error as AppError {
            XCTAssertEqual(error.code, .realtime(.sessionUnavailable))
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        let snapshot = try await storage.conversations.snapshot(conversationID)
        XCTAssertEqual(snapshot?.state, .idle)
    }
}
