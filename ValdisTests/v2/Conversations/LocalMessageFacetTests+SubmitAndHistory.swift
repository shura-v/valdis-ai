import XCTest
import Vapor
@testable import Valdis

extension LocalMessageFacetTests {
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
            inferenceSessions: makeInferenceSessionsStub(session: session),
            locationAuthorization: .testValue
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
            inferenceSessions: makeInferenceSessionsStub(session: session),
            locationAuthorization: .testValue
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
            inferenceSessions: makeInferenceSessionsStub(session: session),
            locationAuthorization: .testValue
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
            inferenceSessions: makeInferenceSessionsStub(session: session),
            locationAuthorization: .testValue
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
            inferenceSessions: makeInferenceSessionsStub(session: session),
            locationAuthorization: .testValue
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
            inferenceSessions: makeInferenceSessionsStub(session: session),
            locationAuthorization: .testValue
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
            inferenceSessions: makeInferenceSessionsStub(session: session),
            locationAuthorization: .testValue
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
            inferenceSessions: makeInferenceSessionsStub(session: session),
            locationAuthorization: .testValue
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
            inferenceSessions: makeInferenceSessionsStub(session: session),
            locationAuthorization: .testValue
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
            inferenceSessions: makeInferenceSessionsStub(session: session),
            locationAuthorization: .testValue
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

    func testEditAcceptsAttachmentOnlyMessage() async throws {
        let storage = try Valdis.Storage.makeInMemoryTestStorage()
        let conversationRepo = storage.conversations
        let messageRepo = storage.messages
        let facet = LocalMessageFacet(
            conversationRepo: conversationRepo,
            messageRepo: messageRepo,
            inferenceRunner: InferenceRunnerStub(),
            eventEmitter: TestEventEmitter(),
            runtimeStore: ConversationRuntimeStore(),
            dateProvider: DateProvider(now: { localFacetFixedDate }),
            locationAuthorization: .testValue
        )

        let conversationID = UUID()
        let messageID = UUID()
        let attachmentID = UUID()
        try await conversationRepo.create(id: conversationID, createdAt: localFacetFixedDate, state: .idle)
        try await messageRepo.upsert(
            MessageSnapshot(
                id: messageID,
                conversationId: conversationID,
                seq: 0,
                isDeleted: false,
                role: .user,
                text: "old text",
                createdAt: localFacetFixedDate,
                updatedAt: localFacetFixedDate
            )
        )

        try await facet.edit(
            LocalMessageEditRequest(
                conversationID: conversationID,
                messageID: messageID,
                text: " \n ",
                attachmentIDs: [attachmentID],
                requestID: UUID()
            )
        )

        let updated = try await messageRepo.snapshot(messageID)
        XCTAssertEqual(updated?.text, "")
        XCTAssertEqual(updated?.attachmentIDs, [attachmentID])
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
            inferenceSessions: makeInferenceSessionsStub(session: session),
            locationAuthorization: .testValue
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
            XCTAssertEqual((error as? AppError)?.code, .provider(.misconfigured))
        }
    }
}
