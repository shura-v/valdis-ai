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
        XCTAssertEqual(recorded.first?.history.map(\.text).last, "Hello")
        XCTAssertEqual(recorded.first?.replyToMessageID, messageID)
        XCTAssertEqual(recorded.first?.session, session)

        let emittedMessages = await eventEmitter.createdMessages
        XCTAssertEqual(emittedMessages.count, 1)
        XCTAssertEqual(emittedMessages.first?.id, messageID)
        XCTAssertEqual(emittedMessages.first?.seq, 0)

        let states = await eventEmitter.stateChanges
        XCTAssertTrue(states.contains { $0.state == .streaming })
    }

    func testSubmitCreatesConversationAndRunsInferenceForAppleProvider() async throws {
        let storage = try Valdis.Storage.makeInMemoryTestStorage()
        let conversationRepo = storage.conversations
        let messageRepo = storage.messages
        let eventEmitter = TestEventEmitter()
        let runner = InferenceRunnerStub()
        let runtimeStore = ConversationRuntimeStore()
        let provider = makeProviderSnapshot(kind: .apple, baseURL: "")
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
        let request = LocalMessageRequest(
            session: session,
            conversationID: conversationID,
            items: [.init(text: "Hello", id: messageID)],
            model: ProviderDefaults.LLM.Apple.defaultModelID,
            params: nil,
            source: .ui
        )

        try await facet.submit(request)

        let recorded = await runner.recordedRequests()
        XCTAssertEqual(recorded.count, 1)
        XCTAssertEqual(recorded.first?.session.provider?.kind, .apple)
    }

    func testSubmitPropagatesPromptMode() async throws {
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
        let request = LocalMessageRequest(
            session: session,
            conversationID: conversationID,
            items: [.init(text: "Voice prompt", id: messageID)],
            model: "gemma",
            params: nil,
            source: .ui,
            promptMode: .voice
        )

        try await facet.submit(request)

        let recorded = await runner.recordedRequests()
        XCTAssertEqual(recorded.count, 1)
        XCTAssertEqual(recorded.first?.promptMode, .voice)
    }

    func testSubmitPropagatesVoiceGenderHint() async throws {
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
        let request = LocalMessageRequest(
            session: session,
            conversationID: conversationID,
            items: [.init(text: "Hint", id: messageID)],
            model: "gemma",
            params: nil,
            source: .ui,
            voiceGenderHint: .female
        )

        try await facet.submit(request)

        let recorded = await runner.recordedRequests()
        XCTAssertEqual(recorded.count, 1)
        XCTAssertEqual(recorded.first?.voiceGenderHint, .female)
    }

    func testIngestPersistsMessagesWithoutRunningInference() async throws {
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

    func testSubmitRestoresDeletedConversation() async throws {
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
        let runtimeStore = ConversationRuntimeStore()
        let provider = makeProviderSnapshot()
        let session = makeSessionState(provider: provider)
        let facet = LocalMessageFacet(
            conversationRepo: conversationRepo,
            messageRepo: messageRepo,
            inferenceRunner: runner,
            eventEmitter: eventEmitter,
            runtimeStore: runtimeStore,
            dateProvider: DateProvider(now: { localFacetFixedDate.addingTimeInterval(2) }),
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
        XCTAssertEqual(recorded.first?.history.map(\.text), [
            "My name is Alice",
            "Nice to meet you, Alice!",
            "What is my name?"
        ])
        XCTAssertEqual(recorded.first?.session, session)
    }

    func testSubmitCollectsImageContextFromTrailingUserTailOnly() async throws {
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
            dateProvider: DateProvider(now: { localFacetFixedDate.addingTimeInterval(3) }),
            inferenceSessions: makeInferenceSessionsStub(session: session)
        )

        let conversationID = UUID()
        try await conversationRepo.create(id: conversationID, createdAt: localFacetFixedDate, state: .idle)

        let earlyAttachment = UUID()
        let tailAttachmentA = UUID()
        let tailAttachmentB = UUID()
        let submitAttachment = UUID()

        let earlyUser = MessageSnapshot(
            id: UUID(),
            conversationId: conversationID,
            seq: 0,
            isDeleted: false,
            role: .user,
            text: "early-user",
            createdAt: localFacetFixedDate,
            updatedAt: localFacetFixedDate,
            attachmentIDs: [earlyAttachment]
        )
        try await messageRepo.upsert(earlyUser)

        let assistant = MessageSnapshot(
            id: UUID(),
            conversationId: conversationID,
            seq: 1,
            isDeleted: false,
            role: .assistant,
            text: "assistant-break",
            createdAt: localFacetFixedDate.addingTimeInterval(1),
            updatedAt: localFacetFixedDate.addingTimeInterval(1)
        )
        try await messageRepo.upsert(assistant)

        let trailingUser = MessageSnapshot(
            id: UUID(),
            conversationId: conversationID,
            seq: 2,
            isDeleted: false,
            role: .user,
            text: "tail-user",
            createdAt: localFacetFixedDate.addingTimeInterval(2),
            updatedAt: localFacetFixedDate.addingTimeInterval(2),
            attachmentIDs: [tailAttachmentA, tailAttachmentB]
        )
        try await messageRepo.upsert(trailingUser)

        let request = LocalMessageRequest(
            session: session,
            conversationID: conversationID,
            items: [.init(text: "submit-user", id: UUID(), attachmentIDs: [submitAttachment])],
            model: "gemma",
            params: nil,
            source: .ui
        )

        try await facet.submit(request)

        let recorded = await runner.recordedRequests()
        XCTAssertEqual(recorded.count, 1)

        let attachmentsByText = Dictionary(uniqueKeysWithValues: (recorded.first?.history ?? []).map {
            ($0.text, $0.attachmentIDs)
        })
        XCTAssertEqual(attachmentsByText["early-user"], [])
        XCTAssertEqual(attachmentsByText["assistant-break"], [])
        XCTAssertEqual(attachmentsByText["tail-user"], [tailAttachmentA, tailAttachmentB])
        XCTAssertEqual(attachmentsByText["submit-user"], [submitAttachment])
    }

    func testSubmitTrimsImageContextToLastTenAttachmentsDeterministically() async throws {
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
            dateProvider: DateProvider(now: { localFacetFixedDate.addingTimeInterval(3) }),
            inferenceSessions: makeInferenceSessionsStub(session: session)
        )

        let conversationID = UUID()
        try await conversationRepo.create(id: conversationID, createdAt: localFacetFixedDate, state: .idle)

        let ids: [UUID] = (0..<12).map { _ in UUID() }
        let userOne = MessageSnapshot(
            id: UUID(),
            conversationId: conversationID,
            seq: 0,
            isDeleted: false,
            role: .user,
            text: "u1",
            createdAt: localFacetFixedDate,
            updatedAt: localFacetFixedDate,
            attachmentIDs: Array(ids[0..<6])
        )
        try await messageRepo.upsert(userOne)

        let userTwo = MessageSnapshot(
            id: UUID(),
            conversationId: conversationID,
            seq: 1,
            isDeleted: false,
            role: .user,
            text: "u2",
            createdAt: localFacetFixedDate.addingTimeInterval(1),
            updatedAt: localFacetFixedDate.addingTimeInterval(1),
            attachmentIDs: Array(ids[6..<11])
        )
        try await messageRepo.upsert(userTwo)

        let request = LocalMessageRequest(
            session: session,
            conversationID: conversationID,
            items: [.init(text: "u3", id: UUID(), attachmentIDs: [ids[11]])],
            model: "gemma",
            params: nil,
            source: .ui
        )

        try await facet.submit(request)

        let recorded = await runner.recordedRequests()
        XCTAssertEqual(recorded.count, 1)

        let attachmentsByText = Dictionary(uniqueKeysWithValues: (recorded.first?.history ?? []).map {
            ($0.text, $0.attachmentIDs)
        })
        XCTAssertEqual(attachmentsByText["u1"], Array(ids[2..<6]))
        XCTAssertEqual(attachmentsByText["u2"], Array(ids[6..<11]))
        XCTAssertEqual(attachmentsByText["u3"], [ids[11]])
    }

    func testEditStartResponseUsesUnifiedNonDeletedHistory() async throws {
        let storage = try Valdis.Storage.makeInMemoryTestStorage()
        let conversationRepo = storage.conversations
        let messageRepo = storage.messages
        let eventEmitter = TestEventEmitter()
        let runner = InferenceRunnerStub()
        let runtimeStore = ConversationRuntimeStore()
        let provider = makeProviderSnapshot(kind: .apple, baseURL: "")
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
        try await conversationRepo.create(id: conversationID, createdAt: localFacetFixedDate, state: .idle)

        let user0 = MessageSnapshot(
            id: UUID(),
            conversationId: conversationID,
            seq: 0,
            isDeleted: false,
            role: .user,
            text: "u0",
            createdAt: localFacetFixedDate,
            updatedAt: localFacetFixedDate
        )
        try await messageRepo.upsert(user0)

        let assistant0 = MessageSnapshot(
            id: UUID(),
            conversationId: conversationID,
            seq: 1,
            isDeleted: false,
            role: .assistant,
            text: "a0",
            createdAt: localFacetFixedDate.addingTimeInterval(1),
            updatedAt: localFacetFixedDate.addingTimeInterval(1)
        )
        try await messageRepo.upsert(assistant0)

        let summary = MessageSnapshot(
            id: UUID(),
            conversationId: conversationID,
            seq: 2,
            isDeleted: false,
            role: .assistant,
            kind: .summaryCheckpoint,
            text: "SUMMARY_BEFORE",
            createdAt: localFacetFixedDate.addingTimeInterval(2),
            updatedAt: localFacetFixedDate.addingTimeInterval(2)
        )
        try await messageRepo.upsert(summary)

        let editedUserId = UUID()
        let editedUser = MessageSnapshot(
            id: editedUserId,
            conversationId: conversationID,
            seq: 3,
            isDeleted: false,
            role: .user,
            text: "edited user text",
            createdAt: localFacetFixedDate.addingTimeInterval(3),
            updatedAt: localFacetFixedDate.addingTimeInterval(3)
        )
        try await messageRepo.upsert(editedUser)

        let laterAssistant = MessageSnapshot(
            id: UUID(),
            conversationId: conversationID,
            seq: 4,
            isDeleted: false,
            role: .assistant,
            text: "later response",
            createdAt: localFacetFixedDate.addingTimeInterval(4),
            updatedAt: localFacetFixedDate.addingTimeInterval(4)
        )
        try await messageRepo.upsert(laterAssistant)
        _ = try await messageRepo.markDeletedAfter(
            reference: editedUser,
            updatedAt: localFacetFixedDate.addingTimeInterval(5)
        )

        let request = LocalMessageRequest(
            session: session,
            conversationID: conversationID,
            items: [],
            model: ProviderDefaults.LLM.Apple.defaultModelID,
            params: nil,
            source: .ui,
            replyTo: editedUserId,
            requestID: UUID(),
            responseID: UUID()
        )

        try await facet.startResponse(request)

        let recorded = await runner.recordedRequests()
        XCTAssertEqual(recorded.count, 1)
        XCTAssertEqual(
            recorded.first?.history.map(\.text),
            ["u0", "a0", "SUMMARY_BEFORE", "edited user text"]
        )
        XCTAssertEqual(recorded.first?.replyToMessageID, editedUserId)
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
            runtimeStore: ConversationRuntimeStore(),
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

    func testNewUserMessageCancelsActiveInference() async throws {
        let storage = try Valdis.Storage.makeInMemoryTestStorage()
        let conversationRepo = storage.conversations
        let messageRepo = storage.messages
        let eventEmitter = TestEventEmitter()
        let runtimeStore = ConversationRuntimeStore()
        let cancellationRecorder = InferenceCancellationRecorder()
        let runner = HangingInferenceRunner()

        let provider = makeProviderSnapshot()
        let sessionState = makeSessionState(provider: provider)

        let inferenceSessions = InferenceSessionsClient(
            current: { _ in nil },
            observeStream: { _, _ in AsyncStream { $0.finish() } },
            withSession: { capability, body in
                guard capability == .llm else { return }
                let testSession = makeTestLlmSession(for: sessionState)
                try await body(testSession, sessionState)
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
            resumeInference: { _ in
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
            }
        )

        let facet = LocalMessageFacet(
            conversationRepo: conversationRepo,
            messageRepo: messageRepo,
            inferenceRunner: runner,
            eventEmitter: eventEmitter,
            runtimeStore: runtimeStore,
            dateProvider: DateProvider(now: { localFacetFixedDate }),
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

        let cancellations = await cancellationRecorder.values()
        XCTAssertEqual(cancellations.count, 1)
        XCTAssertEqual(cancellations.first?.conversationID, conversationID)
        XCTAssertEqual(cancellations.first?.responseID, firstRequest.responseID)

        let hasActive = await runtimeStore.hasActiveInference(for: conversationID)
        XCTAssertFalse(hasActive, "Inference store should clear pending entry after cancellation path")

        await runner.finish()
        try await startTask.value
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
    phase: SessionPhase = .connected
) -> SessionState {
    SessionState(
        capability: .llm,
        provider: provider,
        phase: phase,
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
            try await body(makeTestLlmSession(for: session), session)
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
}

private func makeTestLlmSession(for state: SessionState) -> LlmSession {
    let provider = state.provider ?? makeProviderSnapshot()
    return LlmSession(
        snapshot: provider,
        capability: TestLlmCapability(),
        policy: SessionPolicy()
    )
}

private actor ReconnectLeaseSource {
    private var states: [SessionState]
    private var failuresRemaining: Int

    init(states: [SessionState], failures: Int) {
        self.states = states
        self.failuresRemaining = failures
    }

    func nextSession() throws -> (LlmSession, SessionState) {
        if failuresRemaining > 0 {
            failuresRemaining -= 1
            throw InferenceSessionsError.sessionUnavailable(.llm)
        }

        guard states.isEmpty == false else {
            throw InferenceSessionsError.sessionUnavailable(.llm)
        }

        let state = states.removeFirst()
        return (makeTestLlmSession(for: state), state)
    }
}

private struct TestLlmCapability: LlmCapability {
    var modelProvisioning: ModelProvisioning? { nil }
    var conversationsFacet: LlmConversationsFacet? { nil }

    func listModels(_ request: LlmModelListRequest) async throws -> [LlmModel] {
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

    func sendMessageIgnored(id _: UUID) async {}

    func sendMessageCreated(
        _ dto: MessageDTO,
        conversationId _: UUID
    ) async throws {
        createdMessages.append(dto)
    }

    func sendMessageUpdated(
        _ dto: MessageDTO,
        conversationId _: UUID
    ) async throws {
        createdMessages.append(dto)
    }

    func sendConversationStateChanged(
        _ dto: ConversationDTO
    ) async {
        stateChanges.append(dto)
    }

    func sendConversationDeleted(conversationId _: UUID) async {}

    func broadcastToAllConnections(
        _ event: any RealtimeEvent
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
        conversationId _: UUID?,
        details _: [String: String]
    ) async {}
}
