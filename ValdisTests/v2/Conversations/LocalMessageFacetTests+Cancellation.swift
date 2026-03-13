import XCTest
import Vapor
@testable import Valdis

extension LocalMessageFacetTests {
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
