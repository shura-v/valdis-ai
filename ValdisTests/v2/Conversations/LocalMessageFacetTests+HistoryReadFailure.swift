import SwiftData
import XCTest
@testable import Valdis

extension LocalMessageFacetTests {
    func testStopDuringAppleHistoryReadDiscardsLateSuccess() async throws {
        try await stopDuringAppleHistoryRead(firstReadFails: false)
    }

    func testStopDuringAppleHistoryReadDiscardsLateFailure() async throws {
        try await stopDuringAppleHistoryRead(firstReadFails: true)
    }

    private func stopDuringAppleHistoryRead(firstReadFails: Bool) async throws {
        let storage = try Storage.makeInMemoryTestStorage(), id = UUID(), nextID = UUID()
        try await storage.conversations.create(id: id, createdAt: localFacetFixedDate, state: .idle)
        let reading = expectation(description: "Apple читает историю первого хода")
        let cancelled = LockedValue(false)
        let release = LockedValue<CheckedContinuation<Void, Never>?>(nil), reads = CallCounter()
        let runner = InferenceRunnerStub(events: [.completed(
            message: .init(conversationID: id, messageID: UUID(), seq: 1, role: .assistant, text: "Ответ B",
                           createdAt: localFacetFixedDate, updatedAt: localFacetFixedDate),
            completion: .init(conversationID: id, responseID: nextID, updatedAt: localFacetFixedDate)
        )])
        let emitter = TestEventEmitter()
        let facet = LocalMessageFacet(
            conversationRepo: storage.conversations, messageRepo: storage.messages,
            inferenceRunner: runner, eventEmitter: emitter, runtimeStore: ConversationRuntimeStore(), dateProvider: .live,
            inferenceSessions: makeInferenceSessionsStub(session: makeSessionState(provider: makeProviderSnapshot(kind: .apple))),
            loadInferenceHistory: { _ in
                if await reads.next() == 1 {
                    await withTaskCancellationHandler {
                        await withCheckedContinuation { release.set($0); reading.fulfill() }
                    } onCancel: { cancelled.set(true) }
                    if firstReadFails { throw CocoaError(.fileReadUnknown) }
                }
                return []
            }
        )
        let request = LocalMessageRequest(conversationID: id, items: [], model: "apple.foundation", params: nil, source: .ui, responseID: UUID())
        let first = Task<Void, Error> { try await facet.startResponse(request) }
        await fulfillment(of: [reading], timeout: 5)
        await facet.cancelActiveInference(conversationId: id)
        XCTAssertTrue(cancelled.get(), "Stop должен отозвать ещё незавершённое чтение")
        try XCTUnwrap(release.get()).resume()
        do { try await first.value } catch { XCTFail("Остановленный ход вернул ошибку: \(error)") }

        let requests = await runner.recordedRequests()
        let states = await emitter.stateChanges.map(\.state)
        let published = await emitter.createdMessages
        let snapshot = try await storage.conversations.snapshot(id)
        XCTAssertTrue(requests.isEmpty)
        XCTAssertTrue(published.isEmpty)
        XCTAssertEqual(states, [.streaming, .idle])
        XCTAssertEqual(snapshot?.state, .idle)

        var next = request
        next.responseID = nextID
        try await facet.startResponse(next)
        let responseIDs = await runner.recordedRequests().map(\.responseID)
        let answers = try await storage.messages.orderedMessages(conversationId: id)
        XCTAssertEqual(responseIDs, [nextID])
        XCTAssertEqual(answers.map(\.text), ["Ответ B"])
    }

    func testFailedDeletionRevokingAppleHistoryReadLeavesSurvivorIdle() async throws {
        let storage = try Storage.makeInMemoryTestStorage(), id = UUID()
        try await storage.conversations.create(id: id, createdAt: localFacetFixedDate, state: .idle)
        let reading = expectation(description: "Apple читает историю")
        let revoked = expectation(description: "Удаление отменило чтение")
        let release = LockedValue<CheckedContinuation<Void, Never>?>(nil)
        let runner = InferenceRunnerStub(), emitter = TestEventEmitter()
        let facet = LocalMessageFacet(
            conversationRepo: storage.conversations, messageRepo: storage.messages,
            inferenceRunner: runner, eventEmitter: emitter, runtimeStore: ConversationRuntimeStore(), dateProvider: .live,
            inferenceSessions: makeInferenceSessionsStub(session: makeSessionState(provider: makeProviderSnapshot(kind: .apple))),
            loadInferenceHistory: { _ in
                await withTaskCancellationHandler {
                    await withCheckedContinuation { release.set($0); reading.fulfill() }
                } onCancel: { revoked.fulfill() }
                return []
            }
        )
        let turn = Task { try await facet.startResponse(.init(conversationID: id, items: [], model: "apple.foundation", params: nil, source: .ui)) }
        await fulfillment(of: [reading], timeout: 5)
        let deletion = Task {
            try await facet.withConversationDeletion(id) { throw CocoaError(.fileWriteUnknown) }
        }
        await fulfillment(of: [revoked], timeout: 5)
        try XCTUnwrap(release.get()).resume()
        do { try await turn.value } catch is CancellationError {}
        do {
            try await deletion.value
            XCTFail("Ошибка удаления должна дойти до вызывающего кода")
        } catch let error as CocoaError {
            XCTAssertEqual(error.code, .fileWriteUnknown)
        }

        let requests = await runner.recordedRequests()
        let snapshot = try await storage.conversations.snapshot(id)
        let states = await emitter.stateChanges.map(\.state)
        XCTAssertTrue(requests.isEmpty)
        XCTAssertEqual(snapshot?.state, .idle)
        XCTAssertEqual(states, [.streaming, .idle])
    }

    func testFailedDeletionAfterSecondAppleCallerCancelsResetsFirstStreamingTurn() async throws {
        let storage = try Storage.makeInMemoryTestStorage(), id = UUID()
        try await storage.conversations.create(id: id, state: .idle)
        let state = makeSessionState(provider: makeProviderSnapshot(kind: .apple))
        let session = makeTestLlmSession(for: state)
        let firstRead = expectation(description: "First turn entered history")
        let secondRead = expectation(description: "Second turn entered history")
        let firstRevoked = expectation(description: "Deletion cancelled first turn")
        let secondRevoked = expectation(description: "Caller cancelled second turn")
        let firstWasCancelled = LockedValue(false)
        let firstGate = AsyncStream<Void>.makeStream(), secondGate = AsyncStream<Void>.makeStream()
        defer {
            firstGate.continuation.finish()
            secondGate.continuation.finish()
        }
        let reads = CallCounter(), runner = InferenceRunnerStub(), emitter = TestEventEmitter()
        let facet = LocalMessageFacet(
            conversationRepo: storage.conversations, messageRepo: storage.messages,
            inferenceRunner: runner, eventEmitter: emitter, runtimeStore: ConversationRuntimeStore(), dateProvider: .live,
            inferenceSessions: .init(withSession: { _, body in try await body(session, state) }),
            loadInferenceHistory: { _ in
                let isFirst = await reads.next() == 1
                await withTaskCancellationHandler {
                    var gate = (isFirst ? firstGate.stream : secondGate.stream).makeAsyncIterator()
                    (isFirst ? firstRead : secondRead).fulfill()
                    _ = await gate.next()
                } onCancel: {
                    if isFirst {
                        firstWasCancelled.set(true)
                        firstRevoked.fulfill()
                    } else {
                        secondRevoked.fulfill()
                    }
                }
                return []
            }
        )
        let request = LocalMessageRequest(conversationID: id, items: [], model: "apple.foundation", params: nil, source: .ui)
        let first = Task { try await facet.startResponse(request) }
        await fulfillment(of: [firstRead], timeout: 5)
        let second = Task { try await facet.startResponse(request) }
        await fulfillment(of: [secondRead], timeout: 5)
        second.cancel()
        await fulfillment(of: [secondRevoked], timeout: 5)
        secondGate.continuation.finish()
        do {
            try await second.value
            XCTFail("Expected caller cancellation")
        } catch is CancellationError {}
        XCTAssertFalse(firstWasCancelled.get())
        let beforeDeletion = try await storage.conversations.snapshot(id)
        XCTAssertEqual(beforeDeletion?.state, .streaming)

        let deletion = Task { try await facet.withConversationDeletion(id) { throw CocoaError(.fileWriteUnknown) } }
        await fulfillment(of: [firstRevoked], timeout: 5)
        firstGate.continuation.finish()
        do { try await first.value } catch is CancellationError {}
        do {
            try await deletion.value
            XCTFail("Expected deletion failure")
        } catch let error as CocoaError {
            XCTAssertEqual(error.code, .fileWriteUnknown)
        }
        let snapshot = try await storage.conversations.snapshot(id)
        let states = await emitter.stateChanges.map(\.state)
        let requests = await runner.recordedRequests()
        XCTAssertTrue(requests.isEmpty)
        XCTAssertEqual(snapshot?.state, .idle)
        XCTAssertEqual(states, [.streaming, .streaming, .idle])
    }

    func testAppleHistoryReadFailureBeforeRunnerDoesNotLeaveConversationStreaming() async throws {
        let storage = try Storage.makeInMemoryTestStorage(), id = UUID()
        try await storage.conversations.create(id: id, createdAt: localFacetFixedDate, state: .idle)
        // Только чтение сообщений неисправно: запись и проверка состояния разговора остаются настоящими.
        let schema = Schema([Message.self])
        let messages = try ModelContainer(for: schema, configurations: [UnreadableHistoryStore.Configuration(schema: schema)])
        let runner = InferenceRunnerStub()
        let facet = LocalMessageFacet(
            conversationRepo: storage.conversations, messageRepo: MessageRepo(modelContainer: messages),
            inferenceRunner: runner, eventEmitter: TestEventEmitter(), runtimeStore: ConversationRuntimeStore(),
            dateProvider: .live, inferenceSessions: makeInferenceSessionsStub(session: makeSessionState(provider: makeProviderSnapshot(kind: .apple)))
        )

        do {
            try await facet.startResponse(.init(conversationID: id, items: [], model: "apple.foundation", params: nil, source: .ui))
            XCTFail("Ошибка чтения истории должна дойти до вызывающего кода")
        } catch let error as AppError {
            XCTAssertEqual(error.code, .storage(.historyLoadFailed))
            XCTAssertEqual(error.underlying?.domain, NSCocoaErrorDomain)
            XCTAssertEqual(error.underlying?.code, CocoaError.Code.fileReadUnknown.rawValue)
        } catch {
            XCTFail("Ожидался AppError при чтении истории, получено: \(error)")
        }
        let requests = await runner.recordedRequests()
        let snapshot = try await storage.conversations.snapshot(id)
        XCTAssertTrue(requests.isEmpty, "При недоступной истории runner не должен запускаться")
        XCTAssertEqual(snapshot?.state, .error)
        XCTAssertEqual(snapshot?.lastAppErrorCode, .storage(.historyLoadFailed))
    }
}

private final class UnreadableHistoryStore: DataStore {
    struct Configuration: DataStoreConfiguration {
        typealias Store = UnreadableHistoryStore
        var schema: Schema?
        let name = "unreadable-history"
    }

    let configuration: Configuration
    let schema: Schema
    let identifier = UUID().uuidString

    init(_ configuration: Configuration, migrationPlan: (any SchemaMigrationPlan.Type)?) throws {
        self.configuration = configuration
        self.schema = try XCTUnwrap(configuration.schema)
    }

    func fetch<T: PersistentModel>(_ request: DataStoreFetchRequest<T>) throws -> DataStoreFetchResult<T, DefaultSnapshot> {
        throw CocoaError(.fileReadUnknown)
    }

    func save(_ request: DataStoreSaveChangesRequest<DefaultSnapshot>) throws -> DataStoreSaveChangesResult<DefaultSnapshot> {
        throw DataStoreError.unsupportedFeature
    }
}
