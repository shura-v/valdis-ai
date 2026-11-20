import XCTest
import Vapor
@testable import Valdis

extension LocalMessageFacetTests {
    func testStopAtAppleRunnerHandoffKeepsNewRegisteredTurn() async throws {
        let id = UUID(), replacement = UUID(), storage = try Storage.makeInMemoryTestStorage()
        try await storage.conversations.create(id: id, createdAt: localFacetFixedDate, state: .idle)
        let runtime = ConversationRuntimeStore(), emitter = TestEventEmitter()
        let sessions = makeInferenceSessionsStub(session: makeSessionState(provider: makeProviderSnapshot(kind: .apple)))
        let entering = expectation(description: "Runner получил подготовленный запрос, но ещё не зарегистрировал его")
        let release = DispatchSemaphore(value: 0)
        let runner = InferenceRunner(
            conversationRepo: storage.conversations, messageRepo: storage.messages, runtimeStore: runtime, eventEmitter: emitter,
            idGenerator: IdGenerator {
                entering.fulfill()
                XCTAssertEqual(release.wait(timeout: .now() + 10), .success)
                return UUID()
            }, inferenceSessions: sessions, promptOrchestrator: .testValue
        )
        let facet = LocalMessageFacet(conversationRepo: storage.conversations, messageRepo: storage.messages,
                                      inferenceRunner: runner, eventEmitter: emitter, runtimeStore: runtime,
                                      dateProvider: .live, inferenceSessions: sessions)
        let stopped = Task<Void, Error> {
            try await facet.startResponse(.init(conversationID: id, items: [], model: "apple.foundation", params: nil, source: .ui, responseID: UUID()))
        }
        await fulfillment(of: [entering], timeout: 5)
        await facet.cancelActiveInference(conversationId: id)
        await runtime.setActive(conversationId: id, inferenceId: UUID(), responseID: replacement)
        release.signal()
        try await stopped.value

        let owner = await runtime.activeResponseID(for: id)
        let states = await emitter.stateChanges.map(\.state)
        XCTAssertEqual(owner, replacement)
        XCTAssertEqual(states, [.streaming, .idle])
    }

    func testStopThenDeleteWaitsForAppleCheckpointPublication() async throws {
        struct CheckpointPrompt: StatefulPromptAssembling {
            func assembleStatefulPrompt(for request: InferenceRequest, mode: PromptMode, inferenceId: UUID) async -> StatefulPrompt? {
                StatefulPrompt(userText: "Hello", summary: "Checkpoint")
            }
        }

        let storage = try Valdis.Storage.makeInMemoryTestStorage(), id = UUID()
        try await storage.conversations.create(id: id, createdAt: localFacetFixedDate, state: .idle)
        let runtime = ConversationRuntimeStore()
        let sessions = makeInferenceSessionsStub(session: makeSessionState(provider: makeProviderSnapshot(kind: .apple)))
        let publishing = expectation(description: "Producer persisted the checkpoint and entered publication")
        let release = AsyncStream<Void>.makeStream()
        defer { release.continuation.finish() }
        let allowPublication = Task { for await _ in release.stream {} }
        let emitter = TestEventEmitter(beforeMessageCreated: { message in
            guard message.kind == .summaryCheckpoint else { return }
            publishing.fulfill()
            await allowPublication.value
        })
        let runner = InferenceRunner(
            conversationRepo: storage.conversations, messageRepo: storage.messages, runtimeStore: runtime, eventEmitter: emitter,
            idGenerator: .live, inferenceSessions: sessions, promptOrchestrator: .testValue, statefulPromptAssembler: CheckpointPrompt()
        )
        let facet = LocalMessageFacet(conversationRepo: storage.conversations, messageRepo: storage.messages,
                                      inferenceRunner: runner, eventEmitter: emitter, runtimeStore: runtime,
                                      dateProvider: .live, inferenceSessions: sessions)
        let turn = Task {
            try await facet.startResponse(.init(conversationID: id, items: [], model: "apple.foundation", params: nil, source: .ui))
        }
        await fulfillment(of: [publishing], timeout: 5)
        let stopped = expectation(description: "Stop returns while the producer is suspended")
        Task {
            await facet.cancelActiveInference(conversationId: id)
            stopped.fulfill()
        }
        await fulfillment(of: [stopped], timeout: 3)

        let deleting = expectation(description: "Deletion requested")
        let earlyDelete = expectation(description: "Deletion overtook checkpoint publication")
        earlyDelete.isInverted = true
        let deletion = Task {
            deleting.fulfill()
            try await facet.withConversationDeletion(id) {
                let published = await emitter.createdMessages.map(\.text)
                if published.isEmpty { earlyDelete.fulfill() }
                XCTAssertEqual(published, ["Checkpoint"])
                try await storage.conversations.delete(id)
            }
        }
        await fulfillment(of: [deleting], timeout: 3)
        await fulfillment(of: [earlyDelete], timeout: 0.2)
        release.continuation.finish()
        try await turn.value
        try await deletion.value
        let deleted = try await storage.conversations.deletionState(for: id)
        XCTAssertEqual(deleted, true)
    }

    func testStoppedTurnIgnoresLateSessionAcquisitionFailure() async throws {
        let storage = try Valdis.Storage.makeInMemoryTestStorage(), id = UUID()
        try await storage.conversations.create(id: id, createdAt: Date(), state: .idle)
        let waiting = expectation(description: "Ход ждёт подключения")
        let release = AsyncStream<Void>.makeStream()
        defer { release.continuation.finish() }
        let facet = LocalMessageFacet(
            conversationRepo: storage.conversations, messageRepo: storage.messages, inferenceRunner: InferenceRunnerStub(),
            eventEmitter: TestEventEmitter(), runtimeStore: ConversationRuntimeStore(), dateProvider: .live,
            inferenceSessions: .init(withSession: { _, _ in
                waiting.fulfill()
                var gate = release.stream.makeAsyncIterator()
                _ = await gate.next()
                throw AppError(code: .provider(.sessionUnavailable))
            })
        )
        let turn = Task<Void, Error> { () async throws -> Void in
            try await facet.startResponse(.init(conversationID: id, items: [], model: "fixture", params: nil, source: .ui))
        }
        await fulfillment(of: [waiting], timeout: 3)
        await facet.cancelActiveInference(conversationId: id)
        release.continuation.finish()
        try await turn.value
        let conversation = try await storage.conversations.snapshot(id)
        XCTAssertEqual(conversation?.state, .idle)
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
            idGenerator: .deterministic,
            locationAuthorization: .testValue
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
