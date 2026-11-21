@testable import Valdis
import AnyLanguageModel
import Foundation
import HTTPTypes
import Vapor
import XCTest

final class LlmSessionTests: XCTestCase {
    func testCommandsDelegateToCapability() async throws {
        let capability = TestLlmCapability()
        let snapshot = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .serverBacked,
            label: "Server-backed",
            baseURL: ""
        )
        let session = LlmSession(
            snapshot: snapshot,
            capability: capability,
            policy: SessionPolicy(eventBufferLimit: 8)
        )

        let listRequest = LlmModelListRequest(requestID: UUID())
        _ = try await session.listModels(listRequest)

        let conversationID = UUID()
        let responseID = UUID()
        let messageID = UUID()
        let inference = LlmInferenceRequest(
            conversationID: conversationID,
            responseID: responseID,
            requestID: responseID,
            replyToMessageID: messageID,
            modelID: "gpt-test"
        )
        let events = try await session.createResponseEvents(inference)
        _ = await LlmResponseResult.collect(from: events)

        let cancellation = LlmResponseCancellation(conversationID: inference.conversationID, responseID: inference.responseID)
        try await session.cancelResponse(cancellation)

        let listed = await capability.listModelRequests
        XCTAssertEqual(listed, [listRequest])
        let inferred = await capability.inferenceRequests
        XCTAssertEqual(inferred, [inference])
        let cancelled = await capability.cancellationRequests
        XCTAssertEqual(cancelled, [cancellation])
    }

    func testLocalDeleteSkipsFacetAndClearsStorage() async throws {
        let storage = try Storage.makeInMemoryTestStorage()
        let storageClient = StorageClient.live(storage: storage)
        let conversationsClient = ConversationsClient.live(storageClient: storageClient)
        let messagesClient = MessagesClient.live(repo: storage.messages)

        let conversationID = UUID()
        let baseline = Date()
        try await storage.conversations.create(
            id: conversationID,
            title: "Local",
            createdAt: baseline,
            state: .idle
        )

        try await storage.messages.insert(
            MessageSnapshot(
                id: UUID(),
                conversationId: conversationID,
                seq: 0,
                role: .user,
                text: "Hello",
                createdAt: baseline,
                updatedAt: baseline
            )
        )

        let facet = RecordingConversationsFacet()
        let capability = TestLlmCapability(conversationsFacet: facet)
        let snapshot = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .http,
            label: "Local",
            baseURL: ""
        )
        let policy = SessionPolicy(eventBufferLimit: 4)
        let session = LlmSession(
            snapshot: snapshot,
            capability: capability,
            policy: policy
        )

        let state = SessionState(
            capability: .llm,
            provider: snapshot,
            phase: .connected,
            failure: nil
        )

        let capabilitySessions = CapabilitySessionsClient(
            current: { _ in state },
            observeStream: { _, _ in AsyncStream { continuation in continuation.finish() } },
            observeHistory: { _ in AsyncStream { continuation in continuation.finish() } },
            withLlmSession: { body in try await body(session, state) },
            withSttSession: { _ in },
            withTtsSession: { _ in },
            withHistorySession: { _ in },
            historySessionSnapshot: { nil },
            updateInventory: { _, _ in },
            refreshInventory: { _ in },
            ensurePersistentConnections: { }
        )

        let messageDeletionClient = MessageDeletionClient.live(
            messages: messagesClient,
            attachments: AttachmentDeletionClient.live(storageAttachments: storageClient.attachments)
        )
        let conversationDeletionClient = ConversationDeletionClient.live(
            conversations: conversationsClient,
            messages: messageDeletionClient
        )
        let localConversationsFacet = LocalConversationsFacet(
            conversations: conversationsClient,
            conversationDeletion: conversationDeletionClient,
            eventEmitter: NoopEventEmitter(),
            withConversationDeletion: { _, delete in try await delete() },
            dateProvider: .live
        )
        let commands = ConversationCommandsClient.live(
            capabilitySessions: capabilitySessions,
            localConversationsFacet: localConversationsFacet
        )

        try await commands.delete(conversationID)

        let conversationSnapshot = try await storage.conversations.snapshot(conversationID)
        XCTAssertNil(conversationSnapshot)

        let remainingMessages = try await storage.messages.orderedMessages(conversationId: conversationID)
        XCTAssertTrue(remainingMessages.isEmpty)

        let recordedDeletes = await facet.deletedConversationIDs()
        XCTAssertTrue(recordedDeletes.isEmpty)
    }

    func testDeleteFallsBackWhenSessionMissing() async throws {
        let storage = try Storage.makeInMemoryTestStorage()
        let storageClient = StorageClient.live(storage: storage)
        let conversationsClient = ConversationsClient.live(storageClient: storageClient)
        let messagesClient = MessagesClient.live(repo: storage.messages)
        let messageDeletionClient = MessageDeletionClient.live(
            messages: messagesClient,
            attachments: AttachmentDeletionClient.live(storageAttachments: storageClient.attachments)
        )
        let conversationDeletionClient = ConversationDeletionClient.live(
            conversations: conversationsClient,
            messages: messageDeletionClient
        )
        let localConversationsFacet = LocalConversationsFacet(
            conversations: conversationsClient,
            conversationDeletion: conversationDeletionClient,
            eventEmitter: NoopEventEmitter(),
            withConversationDeletion: { _, delete in try await delete() },
            dateProvider: .live
        )

        let conversationID = UUID()
        let baseline = Date()
        try await storage.conversations.create(
            id: conversationID,
            title: "Offline",
            createdAt: baseline,
            state: .idle
        )

        try await storage.messages.insert(
            MessageSnapshot(
                id: UUID(),
                conversationId: conversationID,
                seq: 0,
                role: .user,
                text: "Hello",
                createdAt: baseline,
                updatedAt: baseline
            )
        )

        let capabilitySessions = CapabilitySessionsClient(
            current: { _ in nil },
            observeStream: { _, _ in AsyncStream { $0.finish() } },
            observeHistory: { _ in AsyncStream { $0.finish() } },
            withLlmSession: { _ in
                throw AppError.llmProviderUnavailable(capability: .llm)
            },
            withSttSession: { _ in },
            withTtsSession: { _ in },
            withHistorySession: { _ in },
            historySessionSnapshot: { nil },
            updateInventory: { _, _ in },
            refreshInventory: { _ in },
            ensurePersistentConnections: { }
        )

        let commands = ConversationCommandsClient.live(
            capabilitySessions: capabilitySessions,
            localConversationsFacet: localConversationsFacet
        )

        await XCTAssertThrowsErrorAsync(
            try await commands.delete(conversationID)
        ) { error in
            XCTAssertEqual((error as? AppError)?.code, .provider(.unavailable))
        }

        let conversationSnapshot = try await storage.conversations.snapshot(conversationID)
        XCTAssertNotNil(conversationSnapshot)

        let remainingMessages = try await storage.messages.orderedMessages(conversationId: conversationID)
        XCTAssertFalse(remainingMessages.isEmpty)
    }

    func testHttpCreateResponseEventsYieldsCompletedText() async throws {
        let transport = AnyLanguageModelFixtureTransport(responses: [AnyLanguageModelFixtureAPI.completions.finalResponse])
        let (session, _) = try makeHttpSession(transport: transport)
        let conversationID = UUID()
        let responseID = UUID()
        let request = LlmInferenceRequest(
            conversationID: conversationID,
            responseID: responseID,
            requestID: UUID(),
            replyToMessageID: nil,
            modelID: "fixture-model",
            promptEnvelope: PromptEnvelope(
                mode: .text,
                language: .appPreferred,
                history: [PromptChunk(role: .user, content: "Compare cities")]
            )
        )

        let events = try await session.createResponseEvents(request)
        let result = await LlmResponseResult.collect(from: events)

        guard case let .completed(message, completion) = result else {
            return XCTFail("Ожидался завершённый ответ, получено: \(String(describing: result))")
        }
        XCTAssertEqual(message.text, "Paris is warmer.")
        XCTAssertEqual(completion.conversation_id, conversationID)
        XCTAssertEqual(completion.response_id, responseID)
        XCTAssertEqual(transport.requests.count, 1)
    }

    func testHttpCancelResponseCancelsActiveTurnAndWaitsForPublication() async throws {
        // Проверка отмены активного HTTP-хода
        let transport = SuspendingHttpTransport()
        defer { transport.release.continuation.finish() }
        let (cancellingSession, _) = try makeHttpSession(transport: transport)
        let conversationID = UUID()
        let responseID = UUID()
        let request = LlmInferenceRequest(
            conversationID: conversationID,
            responseID: responseID,
            requestID: UUID(),
            replyToMessageID: nil,
            modelID: "fixture-model",
            promptEnvelope: PromptEnvelope(
                mode: .text,
                language: .appPreferred,
                history: [PromptChunk(role: .user, content: "Wait for cancel")]
            )
        )

        let eventsTask = Task { try await cancellingSession.createResponseEvents(request) }
        defer { eventsTask.cancel() }
        await fulfillment(of: [transport.started], timeout: 5)

        let eventsFinished = expectation(description: "Получен финал HTTP-хода")
        let cancelTask = Task {
            defer { eventsFinished.fulfill() }
            try await cancellingSession.cancelResponse(
                LlmResponseCancellation(conversationID: conversationID, responseID: responseID)
            )
            let events = try await eventsTask.value
            return await LlmResponseResult.collect(from: events)
        }
        defer { cancelTask.cancel() }
        let completion = await XCTWaiter.fulfillment(of: [transport.cancelled, eventsFinished], timeout: 2)
        guard completion == .completed else { return XCTFail("Отмена не завершила транспорт и HTTP-ход") }
        let cancelledResult = try await cancelTask.value
        guard case let .cancelled(payload) = cancelledResult else {
            return XCTFail("Ожидалась отмена HTTP-хода, получено: \(String(describing: cancelledResult))")
        }
        XCTAssertEqual(payload.conversationID, conversationID)
        XCTAssertEqual(payload.responseID, responseID)

        // Проверка ожидания публикации при waitForPublication: true
        let fastTransport = AnyLanguageModelFixtureTransport(responses: [AnyLanguageModelFixtureAPI.completions.finalResponse])
        let (publishingSession, _) = try makeHttpSession(transport: fastTransport)
        let publishingStarted = expectation(description: "Публикация началась")
        let publicationGate = AsyncStream<Void>.makeStream()
        defer { publicationGate.continuation.finish() }
        let published = LockedValue(false)

        let turnTask = Task<Void, Error> {
            try await publishingSession.runHttpTurn(
                conversationID: conversationID,
                responseID: responseID
            ) { http, _ in
                try await http.complete(request, executeTool: nil)
            } finish: { _ in
                publishingStarted.fulfill()
                var iterator = publicationGate.stream.makeAsyncIterator()
                _ = await iterator.next()
                published.withValue { $0 = true }
            }
        }
        await fulfillment(of: [publishingStarted], timeout: 5)

        func checkPublicationBarrier(on session: isolated LlmSession) async throws {
            // На том же акторе gate откроется только когда cancelResponse уступит выполнение.
            Task {
                session.assertIsolated()
                publicationGate.continuation.finish()
            }
            try await session.cancelResponse(
                LlmResponseCancellation(conversationID: conversationID, responseID: UUID()),
                waitForPublication: true
            )
            XCTAssertTrue(published.get(), "Отмена другого responseID вернулась до конца публикации")
        }
        try await checkPublicationBarrier(on: publishingSession)
        try await turnTask.value
    }

    func testHttpSummarizeDelegatesToCapability() async throws {
        let transport = AnyLanguageModelFixtureTransport(responses: [AnyLanguageModelFixtureAPI.completions.finalResponse])
        let (session, _) = try makeHttpSession(transport: transport)
        let envelope = PromptEnvelope(
            mode: .text,
            language: .appPreferred,
            history: [PromptChunk(role: .user, content: "Summarize this conversation")]
        )
        let request = LlmInferenceRequest(
            conversationID: UUID(),
            responseID: UUID(),
            requestID: UUID(),
            replyToMessageID: nil,
            modelID: "fixture-model",
            promptEnvelope: envelope
        )

        let summary = try await session.summarize(request: request, promptEnvelope: envelope)
        XCTAssertEqual(summary, "Paris is warmer.")
        XCTAssertEqual(transport.requests.count, 1)
    }

    func testHttpResumeResponseEventsRejectsWithResumeUnavailable() async throws {
        let transport = AnyLanguageModelFixtureTransport(responses: [])
        let (session, _) = try makeHttpSession(transport: transport)
        let resumeRequest = LlmResponseResumeRequest(
            conversationID: UUID(),
            responseID: UUID(),
            requestID: UUID(),
            replyToMessageID: nil,
            modelID: "fixture-model",
            params: nil
        )

        await XCTAssertThrowsErrorAsync(
            try await session.resumeResponseEvents(resumeRequest)
        ) { error in
            XCTAssertEqual((error as? AppError)?.code, .inference(.resumeUnavailable))
        }
    }
}

private func makeHttpSession(
    transport: any HTTPTransport
) throws -> (LlmSession, HttpLlmCapability) {
    let snapshot = ProviderSnapshot(
        id: UUID(),
        capability: .llm,
        kind: .http,
        label: "HTTP",
        baseURL: "https://fixture.invalid/proxy/v1"
    )
    let capability = HttpLlmCapability(
        configuration: try .init(apiType: .completions, baseURL: snapshot.baseURL),
        transport: transport
    )
    let session = LlmSession(
        snapshot: snapshot,
        capability: capability,
        policy: SessionPolicy(eventBufferLimit: 8)
    )
    return (session, capability)
}

private struct SuspendingHttpTransport: HTTPTransport {
    let started = XCTestExpectation(description: "HTTP-запрос запущен")
    let cancelled = XCTestExpectation(description: "Задача транспорта отменена")
    let release = AsyncStream<Void>.makeStream()

    func send<Return>(
        request: HTTPRequest,
        body: Data?,
        timeout: Duration?,
        responseHandler: @concurrent (HTTPResponse, HTTPResponseBody) async throws -> Return
    ) async throws -> Return {
        _ = (request, body, timeout, responseHandler)
        started.fulfill()
        var gate = release.stream.makeAsyncIterator()
        _ = await gate.next()
        guard Task.isCancelled else { throw URLError(.timedOut) }
        cancelled.fulfill()
        throw CancellationError()
    }
}

private actor TestLlmCapability: LlmCapability {
    private var storedListModelRequests: [LlmModelListRequest] = []
    private var storedInferenceRequests: [LlmInferenceRequest] = []
    private var storedCancellationRequests: [LlmResponseCancellation] = []
    nonisolated let facet: LlmConversationsFacet?

    init(conversationsFacet: LlmConversationsFacet? = nil) {
        self.facet = conversationsFacet
    }

    nonisolated var modelProvisioning: ModelProvisioning? { nil }
    nonisolated var conversationsFacet: LlmConversationsFacet? { facet }

    func listModels(_ request: LlmModelListRequest) async throws -> [LlmModel] {
        storedListModelRequests.append(request)
        return []
    }

    func createResponseEvents(_ request: LlmInferenceRequest) async throws -> AsyncStream<InferenceEvent> {
        storedInferenceRequests.append(request)
        return LlmResponseResult.completed(
            message: ConversationItemAddedEvent(
                conversation_id: request.conversationID,
                message: MessageDTO(
                    id: UUID(),
                    conversation_id: request.conversationID,
                    seq: 0,
                    role: .assistant,
                    text: "",
                    created_at: Date(),
                    updated_at: Date()
                )
            ),
            completion: ConversationResponseCompletedEvent(
                conversation_id: request.conversationID,
                response_id: request.responseID,
                updated_at: Date()
            )
        ).stream()
    }

    func cancelResponse(_ cancellation: LlmResponseCancellation) async throws {
        storedCancellationRequests.append(cancellation)
    }

    var listModelRequests: [LlmModelListRequest] { get async { storedListModelRequests } }
    var inferenceRequests: [LlmInferenceRequest] { get async { storedInferenceRequests } }
    var cancellationRequests: [LlmResponseCancellation] { get async { storedCancellationRequests } }
}

private actor RecordingConversationsFacet: LlmConversationsFacet {
    private var deleted: [UUID] = []

    func createConversation(id: UUID, title: String?) async throws {
        _ = (id, title)
    }

    func editConversation(id: UUID, title: String?) async throws {
        _ = (id, title)
    }

    func deleteConversation(id: UUID) async throws {
        deleted.append(id)
    }

    func deletedConversationIDs() -> [UUID] {
        deleted
    }
}

private struct NoopEventEmitter: RealtimeEventEmitting {
    func sendMessageIgnored(id: UUID) async {}
    func sendMessageCreated(_ dto: MessageDTO, conversationId: UUID) async throws {}
    func sendMessageUpdated(_ dto: MessageDTO, conversationId: UUID) async throws {}
    func sendConversationDeleted(conversationId: UUID) async {}
    func broadcastToAllConnections(_ event: any RealtimeEvent) async {}
    func sendError(
        appError: AppError,
        ws: WebSocket?,
        conversationId: UUID?,
        requestId: String?,
        fallbackDetails: [String: String]
    ) async {}
}
