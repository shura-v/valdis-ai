import XCTest
import Vapor
@testable import Valdis

@MainActor
final class LocalMessageFacetTests: XCTestCase {
    func testSubmitCreatesConversationAndRunsInference() async throws {
        let storage = try Valdis.Storage.makeInMemoryTestStorage()
        let conversationRepo = storage.conversations
        let messageRepo = storage.messages
        let eventEmitter = TestEventEmitter()
        let runner = InferenceRunnerStub()
        let inferenceStore = InferenceContextStore()
        let provider = makeProviderSnapshot()
        let session = makeSessionState(provider: provider)
        let facet = LocalMessageFacet(
            conversationRepo: conversationRepo,
            messageRepo: messageRepo,
            inferenceRunner: runner,
            eventEmitter: eventEmitter,
            inferenceStore: inferenceStore,
            dateProvider: DateProvider(now: { localFacetFixedDate }),
            promptBuilder: LocalPromptBuilder(historyLimit: 40),
            inferenceSessions: makeInferenceSessionsStub(session: session)
        )

        let conversationID = UUID()
        let messageID = UUID()
        let request = LocalMessageRequest(
            session: session,
            conversationID: conversationID,
            items: [.init(text: "Hello", id: messageID)],
            model: "gemma",
            params: nil,
            source: .ui
        )

        try await facet.submit(request)

        let snapshot = try await conversationRepo.snapshot(conversationID)
        XCTAssertNotNil(snapshot)
        XCTAssertEqual(snapshot?.state, .streaming)
        XCTAssertEqual(snapshot?.isDeleted, false)

        let message = try await messageRepo.getSnapshot(messageID)
        XCTAssertEqual(message?.text, "Hello")
        XCTAssertEqual(message?.role, .user)

        let recorded = await runner.recordedRequests()
        XCTAssertEqual(recorded.count, 1)
        XCTAssertEqual(recorded.first?.prompt, "User: Hello")
        XCTAssertEqual(recorded.first?.replyToMessageID, messageID)
        XCTAssertEqual(recorded.first?.session, session)

        let emittedMessages = await eventEmitter.createdMessages
        XCTAssertEqual(emittedMessages.count, 1)
        XCTAssertEqual(emittedMessages.first?.id, messageID)
        XCTAssertGreaterThan(emittedMessages.first?.seq ?? 0, 0)

        let states = await eventEmitter.stateChanges
        XCTAssertTrue(states.contains { $0.state == .streaming })
    }

    func testIngestPersistsMessagesWithoutRunningInference() async throws {
        let storage = try Valdis.Storage.makeInMemoryTestStorage()
        let conversationRepo = storage.conversations
        let messageRepo = storage.messages
        let eventEmitter = TestEventEmitter()
        let runner = InferenceRunnerStub()
        let inferenceStore = InferenceContextStore()
        let provider = makeProviderSnapshot()
        let session = makeSessionState(provider: provider)
        let facet = LocalMessageFacet(
            conversationRepo: conversationRepo,
            messageRepo: messageRepo,
            inferenceRunner: runner,
            eventEmitter: eventEmitter,
            inferenceStore: inferenceStore,
            dateProvider: DateProvider(now: { localFacetFixedDate }),
            promptBuilder: LocalPromptBuilder(historyLimit: 40),
            inferenceSessions: makeInferenceSessionsStub(session: session)
        )

        let conversationID = UUID()
        let messageID = UUID()
        let request = LocalMessageRequest(
            session: session,
            conversationID: conversationID,
            items: [.init(text: "Hello", id: messageID)],
            model: nil,
            params: nil,
            source: .ui
        )

        try await facet.ingest(request)

        let snapshot = try await conversationRepo.snapshot(conversationID)
        XCTAssertEqual(snapshot?.state, .idle)

        let storedMessage = try await messageRepo.getSnapshot(messageID)
        XCTAssertEqual(storedMessage?.text, "Hello")
        XCTAssertEqual(storedMessage?.role, .user)

        let recorded = await runner.recordedRequests()
        XCTAssertTrue(recorded.isEmpty)

        let states = await eventEmitter.stateChanges
        XCTAssertTrue(states.isEmpty)
    }

    func testStartResponseRequiresModel() async throws {
        let storage = try Valdis.Storage.makeInMemoryTestStorage()
        let facet = LocalMessageFacet(
            conversationRepo: storage.conversations,
            messageRepo: storage.messages,
            inferenceRunner: InferenceRunnerStub(),
            eventEmitter: TestEventEmitter(),
            inferenceStore: InferenceContextStore(),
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
        let inferenceStore = InferenceContextStore()
        let provider = makeProviderSnapshot()
        let session = makeSessionState(provider: provider)
        let facet = LocalMessageFacet(
            conversationRepo: conversationRepo,
            messageRepo: messageRepo,
            inferenceRunner: runner,
            eventEmitter: eventEmitter,
            inferenceStore: inferenceStore,
            dateProvider: DateProvider(now: { localFacetFixedDate }),
            promptBuilder: LocalPromptBuilder(historyLimit: 40),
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

        let responseParams = LLMParams(maxContextMessages: 8)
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

    func testSubmitRestoresDeletedConversation() async throws {
        let storage = try Valdis.Storage.makeInMemoryTestStorage()
        let conversationRepo = storage.conversations
        let messageRepo = storage.messages
        let eventEmitter = TestEventEmitter()
        let runner = InferenceRunnerStub()
        let inferenceStore = InferenceContextStore()
        let provider = makeProviderSnapshot()
        let session = makeSessionState(provider: provider)
        let facet = LocalMessageFacet(
            conversationRepo: conversationRepo,
            messageRepo: messageRepo,
            inferenceRunner: runner,
            eventEmitter: eventEmitter,
            inferenceStore: inferenceStore,
            dateProvider: DateProvider(now: { localFacetFixedDate }),
            promptBuilder: LocalPromptBuilder(historyLimit: 40),
            inferenceSessions: makeInferenceSessionsStub(session: session)
        )

        let conversationID = UUID()
        try await conversationRepo.create(id: conversationID, createdAt: localFacetFixedDate, state: .idle)
        _ = try await conversationRepo.delete(conversationID)

        let messageID = UUID()
        let request = LocalMessageRequest(
            session: session,
            conversationID: conversationID,
            items: [.init(text: "Hi again", id: messageID)],
            model: "gemma",
            params: nil,
            source: .ui
        )

        try await facet.submit(request)

        let deletionStateAfter = try await conversationRepo.deletionState(for: conversationID)
        XCTAssertEqual(deletionStateAfter, false)

        let storedMessage = try await messageRepo.getSnapshot(messageID)
        XCTAssertNotNil(storedMessage)
        XCTAssertEqual(storedMessage?.conversationId, conversationID)
    }

    func testSubmitIncludesConversationHistoryInPrompt() async throws {
        let storage = try Valdis.Storage.makeInMemoryTestStorage()
        let conversationRepo = storage.conversations
        let messageRepo = storage.messages
        let eventEmitter = TestEventEmitter()
        let runner = InferenceRunnerStub()
        let inferenceStore = InferenceContextStore()
        let provider = makeProviderSnapshot()
        let session = makeSessionState(provider: provider)
        let facet = LocalMessageFacet(
            conversationRepo: conversationRepo,
            messageRepo: messageRepo,
            inferenceRunner: runner,
            eventEmitter: eventEmitter,
            inferenceStore: inferenceStore,
            dateProvider: DateProvider(now: { localFacetFixedDate }),
            promptBuilder: LocalPromptBuilder(historyLimit: 10),
            inferenceSessions: makeInferenceSessionsStub(session: session)
        )

        let conversationID = UUID()
        try await conversationRepo.create(id: conversationID, createdAt: localFacetFixedDate, state: .idle)

        let firstUser = MessageSnapshot(
            id: UUID(),
            conversationId: conversationID,
            seq: 0,
            isDeleted: false,
            role: .user,
            text: "My name is Alice",
            createdAt: localFacetFixedDate,
            updatedAt: localFacetFixedDate
        )
        try await messageRepo.upsert(firstUser)

        let assistantReply = MessageSnapshot(
            id: UUID(),
            conversationId: conversationID,
            seq: 0,
            isDeleted: false,
            role: .assistant,
            text: "Nice to meet you, Alice!",
            createdAt: localFacetFixedDate.addingTimeInterval(1),
            updatedAt: localFacetFixedDate.addingTimeInterval(1)
        )
        try await messageRepo.upsert(assistantReply)

        let messageID = UUID()
        let request = LocalMessageRequest(
            session: session,
            conversationID: conversationID,
            items: [.init(text: "What is my name?", id: messageID)],
            model: "gemma",
            params: nil,
            source: .ui
        )

        try await facet.submit(request)

        let recorded = await runner.recordedRequests()
        XCTAssertEqual(recorded.count, 1)
        let expectedPrompt = "User: My name is Alice\n\nAssistant: Nice to meet you, Alice!\n\nUser: What is my name?"
        XCTAssertEqual(recorded.first?.prompt, expectedPrompt)
        XCTAssertEqual(recorded.first?.session, session)
    }

    func testSubmitAcceptsServerBackedProvider() async throws {
        let storage = try Valdis.Storage.makeInMemoryTestStorage()
        let provider = makeProviderSnapshot(
            kind: .serverBacked,
            baseURL: "https://example.com"
        )
        let session = makeSessionState(provider: provider)
        let facet = LocalMessageFacet(
            conversationRepo: storage.conversations,
            messageRepo: storage.messages,
            inferenceRunner: InferenceRunnerStub(),
            eventEmitter: TestEventEmitter(),
            inferenceStore: InferenceContextStore(),
            dateProvider: DateProvider(now: { localFacetFixedDate }),
            inferenceSessions: makeInferenceSessionsStub(session: session)
        )

        let request = LocalMessageRequest(
            session: session,
            conversationID: UUID(),
            items: [.init(text: "Hello", id: UUID())],
            model: "remote",
            params: nil,
            source: .ui
        )

        do {
            try await facet.submit(request)
            XCTFail("Expected server backed error")
        } catch {
            XCTAssertEqual(error as? LocalMessageFacetError, .serverBackedProvider(kind: .serverBacked))
        }
    }

    func testStartResponseCompletesWithoutDisconnectHooks() async throws {
        let storage = try Valdis.Storage.makeInMemoryTestStorage()
        let conversationRepo = storage.conversations
        let messageRepo = storage.messages
        let eventEmitter = TestEventEmitter()
        let runner = InferenceRunnerStub()
        let inferenceStore = InferenceContextStore()
        let provider = makeProviderSnapshot()
        let connectionId = UUID()
        let session = makeSessionState(provider: provider, connectionId: connectionId)
        let hookRecorder = HookRecorder()
        let inferenceSessions = InferenceSessionsClient(
            current: { capability in
                capability == .llm ? session : nil
            },
            observeStream: { _, _ in AsyncStream { $0.finish() } },
            withSession: { capability, body in
                guard capability == .llm else { return }
                let lease = SessionLease(
                    session: makeTestLlmSession(for: session),
                    state: session,
                    token: SessionLeaseToken(capability: .llm, connectionId: connectionId)
                )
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
            addBeforeDisconnectHook: { capability, handler in
                await hookRecorder.recordAdd(capability: capability, handler: handler)
                return nil
            },
            removeBeforeDisconnectHook: { token in
                await hookRecorder.recordRemoval(token)
            }
        )

        let facet = LocalMessageFacet(
            conversationRepo: conversationRepo,
            messageRepo: messageRepo,
            inferenceRunner: runner,
            eventEmitter: eventEmitter,
            inferenceStore: inferenceStore,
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
            source: .realtime(connectionId: connectionId)
        )
        try await facet.ingest(ingestRequest)

        let startRequest = LocalMessageRequest(
            session: session,
            conversationID: conversationID,
            items: [],
            model: "llama",
            params: nil,
            source: .realtime(connectionId: connectionId),
            replyTo: messageID,
            requestID: UUID(),
            responseID: UUID()
        )

        try await facet.startResponse(startRequest)

        let streamingSnapshot = try await conversationRepo.snapshot(conversationID)
        XCTAssertEqual(streamingSnapshot?.state, .streaming)
        let hasActive = await inferenceStore.hasActiveInference(for: conversationID)
        XCTAssertFalse(hasActive)
        let additionCount = await hookRecorder.additionsCount()
        XCTAssertEqual(additionCount, 0)
        let removalCount = await hookRecorder.removalsCount()
        XCTAssertEqual(removalCount, 0)
    }

    func testStartResponseRecoversAfterSessionReconnect() async throws {
        let storage = try Valdis.Storage.makeInMemoryTestStorage()
        let conversationRepo = storage.conversations
        let messageRepo = storage.messages
        let eventEmitter = TestEventEmitter()
        let runner = InferenceRunnerStub()
        let inferenceStore = InferenceContextStore()
        let provider = makeProviderSnapshot()
        let reconnectState = makeSessionState(provider: provider, connectionId: UUID())
        let leaseSource = ReconnectLeaseSource(
            states: [reconnectState],
            failures: 1
        )

        let inferenceSessions = InferenceSessionsClient(
            current: { _ in nil },
            observeStream: { _, _ in AsyncStream { $0.finish() } },
            withSession: { capability, body in
                guard capability == .llm else { return }
                let lease = try await leaseSource.nextLease()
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

        let facet = LocalMessageFacet(
            conversationRepo: conversationRepo,
            messageRepo: messageRepo,
            inferenceRunner: runner,
            eventEmitter: eventEmitter,
            inferenceStore: inferenceStore,
            dateProvider: DateProvider(now: { localFacetFixedDate }),
            promptBuilder: LocalPromptBuilder(historyLimit: 8),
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
        XCTAssertEqual(recorded.first?.session.connectionId, reconnectState.connectionId)
    }

    func testNewUserMessageCancelsActiveInference() async throws {
        let storage = try Valdis.Storage.makeInMemoryTestStorage()
        let conversationRepo = storage.conversations
        let messageRepo = storage.messages
        let eventEmitter = TestEventEmitter()
        let inferenceStore = InferenceContextStore()
        let cancellationRecorder = InferenceCancellationRecorder()
        let runner = HangingInferenceRunner()

        let provider = makeProviderSnapshot()
        let sessionState = makeSessionState(provider: provider, connectionId: UUID())

        let inferenceSessions = InferenceSessionsClient(
            current: { _ in nil },
            observeStream: { _, _ in AsyncStream { $0.finish() } },
            withSession: { capability, body in
                guard capability == .llm else { return }
                let lease = SessionLease(
                    session: makeTestLlmSession(for: sessionState),
                    state: sessionState,
                    token: SessionLeaseToken(capability: .llm, connectionId: sessionState.connectionId)
                )
                try await body(lease)
            },
            runInference: { _ in
                .cancelled(
                    ConversationResponseCancelledEvent(
                        conversationID: UUID(),
                        responseID: UUID(),
                        updatedAt: Date()
                    )
                )
            },
            cancelInference: { cancellation in
                await cancellationRecorder.record(cancellation)
            },
            addBeforeDisconnectHook: { _, _ in nil },
            removeBeforeDisconnectHook: { _ in }
        )

        let facet = LocalMessageFacet(
            conversationRepo: conversationRepo,
            messageRepo: messageRepo,
            inferenceRunner: runner,
            eventEmitter: eventEmitter,
            inferenceStore: inferenceStore,
            dateProvider: DateProvider(now: { localFacetFixedDate }),
            promptBuilder: LocalPromptBuilder(historyLimit: 8),
            inferenceSessions: inferenceSessions,
            idGenerator: .deterministic
        )

        let conversationID = UUID()
        try await conversationRepo.create(
            id: conversationID,
            createdAt: localFacetFixedDate,
            state: .idle
        )

        let firstRequest = LocalMessageRequest(
            conversationID: conversationID,
            items: [.init(text: "Hello", id: UUID())],
            model: "gemma",
            params: nil,
            source: .ui,
            requestID: UUID(),
            responseID: UUID()
        )
        try await facet.ingest(firstRequest)

        let startTask = Task {
            try await facet.startResponse(firstRequest)
        }
        await runner.waitForRun()

        let secondRequest = LocalMessageRequest(
            conversationID: conversationID,
            items: [.init(text: "Ping", id: UUID())],
            model: "gemma",
            params: nil,
            source: .ui,
            requestID: UUID(),
            responseID: UUID()
        )
        try await facet.ingest(secondRequest)

        let recordedCancellations = await cancellationRecorder.values()
        XCTAssertEqual(recordedCancellations.count, 1)
        XCTAssertEqual(recordedCancellations.first?.conversationID, conversationID)
        XCTAssertEqual(recordedCancellations.first?.responseID, firstRequest.responseID)

        await runner.finish()
        try await startTask.value
    }

    func testCancelActiveForConnectionIsNoop() async throws {
        let storage = try Valdis.Storage.makeInMemoryTestStorage()
        let conversationRepo = storage.conversations
        let messageRepo = storage.messages
        let eventEmitter = TestEventEmitter()
        let inferenceStore = InferenceContextStore()
        let facet = LocalMessageFacet(
            conversationRepo: conversationRepo,
            messageRepo: messageRepo,
            inferenceRunner: InferenceRunnerStub(),
            eventEmitter: eventEmitter,
            inferenceStore: inferenceStore,
            dateProvider: DateProvider(now: { localFacetFixedDate })
        )

        let conversationId = UUID()
        try await conversationRepo.create(
            id: conversationId,
            createdAt: localFacetFixedDate,
            state: .streaming
        )

        let connectionId = UUID()
        await inferenceStore.setActive(
            conversationId: conversationId,
            inferenceId: UUID()
        )

        await facet.cancelActiveForConnection(connectionId)

        let snapshot = try await conversationRepo.snapshot(conversationId)
        XCTAssertEqual(snapshot?.state, .streaming)
        let stillActive = await inferenceStore.hasActiveInference(for: conversationId)
        XCTAssertTrue(stillActive)
        let emittedStates = await eventEmitter.stateChanges
        XCTAssertTrue(emittedStates.isEmpty)
    }

    func testBeforeDisconnectCancellationLeavesActiveInferencesIntact() async throws {
        let storage = try Valdis.Storage.makeInMemoryTestStorage()
        let conversationRepo = storage.conversations
        let messageRepo = storage.messages
        let eventEmitter = TestEventEmitter()
        let inferenceStore = InferenceContextStore()
        let facet = LocalMessageFacet(
            conversationRepo: conversationRepo,
            messageRepo: messageRepo,
            inferenceRunner: InferenceRunnerStub(),
            eventEmitter: eventEmitter,
            inferenceStore: inferenceStore,
            dateProvider: DateProvider(now: { localFacetFixedDate })
        )

        let firstConversation = UUID()
        let secondConversation = UUID()
        try await conversationRepo.create(
            id: firstConversation,
            createdAt: localFacetFixedDate,
            state: .streaming
        )
        try await conversationRepo.create(
            id: secondConversation,
            createdAt: localFacetFixedDate,
            state: .streaming
        )

        await inferenceStore.setActive(
            conversationId: firstConversation,
            inferenceId: UUID()
        )
        await inferenceStore.setActive(
            conversationId: secondConversation,
            inferenceId: UUID()
        )

        let connectionId = UUID()
        await facet.cancelActiveForConnection(connectionId)

        let firstSnapshot = try await conversationRepo.snapshot(firstConversation)
        XCTAssertEqual(firstSnapshot?.state, .streaming)
        let secondSnapshot = try await conversationRepo.snapshot(secondConversation)
        XCTAssertEqual(secondSnapshot?.state, .streaming)

        let firstActive = await inferenceStore.hasActiveInference(for: firstConversation)
        XCTAssertTrue(firstActive)
        let secondActive = await inferenceStore.hasActiveInference(for: secondConversation)
        XCTAssertTrue(secondActive)
        let emittedStates = await eventEmitter.stateChanges
        XCTAssertTrue(emittedStates.isEmpty)
    }
}

private let localFacetFixedDate = Date(timeIntervalSince1970: 1_700_000_000)

private func makeProviderSnapshot(
    id: UUID = UUID(),
    kind: ProviderKind = .ollama,
    baseURL: String = "http://localhost"
) -> ProviderSnapshot {
    ProviderSnapshot(
        id: id,
        capability: .llm,
        kind: kind,
        label: "Test Provider",
        baseURL: baseURL,
        authKind: .none,
        keychainRef: "kc.test",
        updatedAt: localFacetFixedDate
    )
}

private func makeSessionState(
    provider: ProviderSnapshot,
    connectionId: UUID? = UUID(),
    phase: SessionPhase = .connected
) -> SessionState {
    SessionState(
        capability: .llm,
        connectionId: connectionId,
        provider: provider,
        phase: phase,
        lastTransitionAt: localFacetFixedDate,
        failure: nil
    )
}

private func makeInferenceSessionsStub(session: SessionState) -> InferenceSessionsClient {
    InferenceSessionsClient(
        current: { capability in
            capability == .llm ? session : nil
        },
        observeStream: { _, _ in AsyncStream { $0.finish() } },
        withSession: { capability, body in
            guard capability == .llm else { return }
            let token = SessionLeaseToken(capability: .llm, connectionId: session.connectionId)
            let lease = SessionLease(
                session: makeTestLlmSession(for: session),
                state: session,
                token: token
            )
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
}

private func makeTestLlmSession(for state: SessionState) -> LlmSession {
    let provider = state.provider ?? makeProviderSnapshot()
    return LlmSession(
        snapshot: provider,
        capability: TestLlmCapability(),
        policy: SessionPolicy()
    )
}

private actor HookRecorder {
    private(set) var additions: [Capability] = []
    private(set) var removals: [DisconnectHookToken] = []

    func recordAdd(
        capability: Capability,
        handler: @escaping @Sendable () async -> Void
    ) {
        additions.append(capability)
        _ = handler
    }

    func recordRemoval(_ token: DisconnectHookToken) {
        removals.append(token)
    }

    func additionsCount() -> Int {
        additions.count
    }

    func removalsCount() -> Int {
        removals.count
    }
}

private actor ReconnectLeaseSource {
    private var states: [SessionState]
    private var failuresRemaining: Int

    init(states: [SessionState], failures: Int) {
        self.states = states
        self.failuresRemaining = failures
    }

    func nextLease() throws -> SessionLease<LlmSession> {
        if failuresRemaining > 0 {
            failuresRemaining -= 1
            throw InferenceSessionsError.sessionUnavailable(.llm)
        }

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

private struct TestLlmCapability: LlmCapability {
    var modelProvisioning: ModelProvisioning? { nil }
    var conversationsFacet: LlmConversationsFacet? { nil }

    func listModels(_ request: LlmModelListRequest) async throws -> [String] {
        _ = request
        return []
    }

    func createResponse(_ request: LlmInferenceRequest) async throws -> LlmResponseResult {
        .cancelled(
            ConversationResponseCancelledEvent(
                conversationID: request.conversationID,
                responseID: request.responseID,
                updatedAt: Date()
            )
        )
    }

    func cancelResponse(_ cancellation: LlmResponseCancellation) async throws {
        _ = cancellation
    }
}

private actor InferenceRunnerStub: InferenceRunning {
    private(set) var recorded: [InferenceRequest] = []

    func run(_ request: InferenceRequest) async throws {
        recorded.append(request)
    }

    func recordedRequests() -> [InferenceRequest] {
        recorded
    }
}

private actor HangingInferenceRunner: InferenceRunning {
    private var recordedRequests: [InferenceRequest] = []
    private let startedPair = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
    private var finishContinuation: CheckedContinuation<Void, Never>?

    func run(_ request: InferenceRequest) async throws {
        recordedRequests.append(request)
        startedPair.continuation.yield(())
        await withCheckedContinuation { continuation in
            finishContinuation = continuation
        }
    }

    func waitForRun() async {
        var iterator = startedPair.stream.makeAsyncIterator()
        _ = await iterator.next()
    }

    func finish() async {
        finishContinuation?.resume()
        finishContinuation = nil
    }
}

private actor InferenceCancellationRecorder {
    private var recorded: [InferenceCancellation] = []

    func record(_ cancellation: InferenceCancellation) {
        recorded.append(cancellation)
    }

    func values() -> [InferenceCancellation] {
        recorded
    }
}

private actor TestEventEmitter: RealtimeEventEmitting {
    private(set) var createdMessages: [MessageDTO] = []
    private(set) var stateChanges: [ConversationDTO] = []

    func sendMessageIgnored(id _: UUID, connectionId _: UUID) async {}

    func sendMessageCreated(
        _ dto: MessageDTO,
        conversationId _: UUID,
        initiating _: UUID?
    ) async throws {
        createdMessages.append(dto)
    }

    func sendMessageUpdated(
        _ dto: MessageDTO,
        conversationId _: UUID,
        initiating _: UUID?
    ) async throws {
        createdMessages.append(dto)
    }

    func sendConversationStateChanged(
        _ dto: ConversationDTO,
        excluding _: UUID?
    ) async {
        stateChanges.append(dto)
    }

    func broadcastToAllConnections(
        _ event: any RealtimeEvent,
        excluding _: UUID?
    ) async {
        if let updated = event as? ConversationUpdatedEvent {
            stateChanges.append(updated.conversation)
        }
        if let created = event as? ConversationCreatedEvent, let dto = created.conversation {
            stateChanges.append(dto)
        }
    }

    func sendError(
        msg _: String,
        ws _: WebSocket?,
        connectionId _: UUID?,
        details _: [String: String]
    ) async {}
}
