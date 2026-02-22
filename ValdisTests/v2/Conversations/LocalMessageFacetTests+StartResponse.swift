import XCTest
import Vapor
@testable import Valdis

extension LocalMessageFacetTests {
    func testStartResponseRequiresModel() async throws {
        let storage = try Valdis.Storage.makeInMemoryTestStorage()
        let facet = LocalMessageFacet(
            conversationRepo: storage.conversations,
            messageRepo: storage.messages,
            inferenceRunner: InferenceRunnerStub(),
            eventEmitter: TestEventEmitter(),
            runtimeStore: ConversationRuntimeStore(),
            dateProvider: DateProvider(now: { localFacetFixedDate })
        )

        let request = LocalMessageRequest(
            session: nil,
            conversationID: UUID(),
            items: [],
            model: nil,
            params: nil,
            source: .ui
        )

        do {
            try await facet.startResponse(request)
            XCTFail("Expected missing model error")
        } catch {
            XCTAssertEqual(error as? LocalMessageFacetError, .missingModel)
        }
    }

    func testStartResponseRunsInferenceAfterIngest() async throws {
        let storage = try Valdis.Storage.makeInMemoryTestStorage()
        let conversationRepo = storage.conversations
        let messageRepo = storage.messages
        let eventEmitter = TestEventEmitter()
        let runner = InferenceRunnerStub()
        let runtimeStore = ConversationRuntimeStore()
        let provider = makeProviderSnapshot()
        let session = makeSessionState(provider: provider)
        let facet = LocalMessageFacet(
            conversationRepo: conversationRepo,
            messageRepo: messageRepo,
            inferenceRunner: runner,
            eventEmitter: eventEmitter,
            runtimeStore: runtimeStore,
            dateProvider: DateProvider(now: { localFacetFixedDate }),
            inferenceSessions: makeInferenceSessionsStub(session: session)
        )

        let conversationID = UUID()
        let messageID = UUID()
        let ingestRequest = LocalMessageRequest(
            session: session,
            conversationID: conversationID,
            items: [.init(text: "Hello", id: messageID)],
            model: nil,
            params: nil,
            source: .ui
        )
        try await facet.ingest(ingestRequest)

        let responseParams = LLMParams(maxPromptTokens: 8)
        let startRequest = LocalMessageRequest(
            session: session,
            conversationID: conversationID,
            items: [],
            model: "llama",
            params: responseParams,
            source: .ui,
            replyTo: messageID,
            requestID: UUID(),
            responseID: UUID()
        )

        try await facet.startResponse(startRequest)

        let snapshot = try await conversationRepo.snapshot(conversationID)
        XCTAssertEqual(snapshot?.state, .streaming)

        let recorded = await runner.recordedRequests()
        XCTAssertEqual(recorded.count, 1)
        XCTAssertEqual(recorded.first?.model, "llama")
        XCTAssertEqual(recorded.first?.params, responseParams)
        XCTAssertEqual(recorded.first?.requestID, startRequest.requestID)
        XCTAssertEqual(recorded.first?.responseID, startRequest.responseID)
        XCTAssertEqual(recorded.first?.replyToMessageID, messageID)
        XCTAssertEqual(recorded.first?.session, session)

        let states = await eventEmitter.stateChanges
        XCTAssertTrue(states.contains { $0.state == .streaming })
    }


    func testStartResponseCompletesWithoutDisconnectHooks() async throws {
        let storage = try Valdis.Storage.makeInMemoryTestStorage()
        let conversationRepo = storage.conversations
        let messageRepo = storage.messages
        let eventEmitter = TestEventEmitter()
        let runner = InferenceRunnerStub()
        let runtimeStore = ConversationRuntimeStore()
        let provider = makeProviderSnapshot()
        let session = makeSessionState(provider: provider)
        let inferenceSessions = InferenceSessionsClient(
            current: { capability in
                capability == .llm ? session : nil
            },
            observeStream: { _, _ in AsyncStream { $0.finish() } },
            withSession: { capability, body in
                guard capability == .llm else { return }
                let testSession = makeTestLlmSession(for: session)
                try await body(testSession, session)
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

        let facet = LocalMessageFacet(
            conversationRepo: conversationRepo,
            messageRepo: messageRepo,
            inferenceRunner: runner,
            eventEmitter: eventEmitter,
            runtimeStore: runtimeStore,
            dateProvider: DateProvider(now: { localFacetFixedDate }),
            inferenceSessions: inferenceSessions
        )

        let conversationID = UUID()
        let messageID = UUID()
        let ingestRequest = LocalMessageRequest(
            session: session,
            conversationID: conversationID,
            items: [.init(text: "Hello", id: messageID)],
            model: nil,
            params: nil,
            source: .realtime
        )
        try await facet.ingest(ingestRequest)

        let startRequest = LocalMessageRequest(
            session: session,
            conversationID: conversationID,
            items: [],
            model: "llama",
            params: nil,
            source: .realtime,
            replyTo: messageID,
            requestID: UUID(),
            responseID: UUID()
        )

        try await facet.startResponse(startRequest)

        let streamingSnapshot = try await conversationRepo.snapshot(conversationID)
        XCTAssertEqual(streamingSnapshot?.state, .streaming)
        let hasActive = await runtimeStore.hasActiveInference(for: conversationID)
        XCTAssertFalse(hasActive)
    }

    func testStartResponseRecoversAfterSessionReconnect() async throws {
        let storage = try Valdis.Storage.makeInMemoryTestStorage()
        let conversationRepo = storage.conversations
        let messageRepo = storage.messages
        let eventEmitter = TestEventEmitter()
        let runner = InferenceRunnerStub()
        let runtimeStore = ConversationRuntimeStore()
        let provider = makeProviderSnapshot()
        let reconnectState = makeSessionState(provider: provider)
        let leaseSource = ReconnectLeaseSource(
            states: [reconnectState],
            failures: 1
        )

        let inferenceSessions = InferenceSessionsClient(
            current: { _ in nil },
            observeStream: { _, _ in AsyncStream { $0.finish() } },
            withSession: { capability, body in
                guard capability == .llm else { return }
                let (session, state) = try await leaseSource.nextSession()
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

        let facet = LocalMessageFacet(
            conversationRepo: conversationRepo,
            messageRepo: messageRepo,
            inferenceRunner: runner,
            eventEmitter: eventEmitter,
            runtimeStore: runtimeStore,
            dateProvider: DateProvider(now: { localFacetFixedDate }),
            inferenceSessions: inferenceSessions
        )

        let conversationID = UUID()
        try await conversationRepo.create(
            id: conversationID,
            createdAt: localFacetFixedDate,
            state: .idle
        )

        let userMessage = MessageSnapshot(
            id: UUID(),
            conversationId: conversationID,
            seq: 0,
            isDeleted: false,
            role: .user,
            text: "Ping?",
            createdAt: localFacetFixedDate,
            updatedAt: localFacetFixedDate
        )
        try await messageRepo.upsert(userMessage)

        let assistantMessage = MessageSnapshot(
            id: UUID(),
            conversationId: conversationID,
            seq: 1,
            isDeleted: false,
            role: .assistant,
            text: "Ready.",
            createdAt: localFacetFixedDate.addingTimeInterval(1),
            updatedAt: localFacetFixedDate.addingTimeInterval(1)
        )
        try await messageRepo.upsert(assistantMessage)

        let request = LocalMessageRequest(
            session: nil,
            conversationID: conversationID,
            items: [],
            model: "gemma",
            params: nil,
            source: .ui,
            replyTo: userMessage.id,
            requestID: UUID(),
            responseID: UUID()
        )

        do {
            try await facet.startResponse(request)
            XCTFail("Expected session unavailable before reconnect")
        } catch let error as LocalMessageFacetError {
            XCTAssertEqual(error, .sessionUnavailable)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        try await facet.startResponse(request)

        let recorded = await runner.recordedRequests()
        XCTAssertEqual(recorded.count, 1)
        XCTAssertEqual(recorded.first?.session.provider?.id, reconnectState.provider?.id)
    }
}
