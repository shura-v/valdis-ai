import ComposableArchitecture
import Dependencies
import Foundation
import Logging
import XCTest
@testable import Valdis

@MainActor
final class RootFlushSubscribeIntegrationTests: XCTestCase {
    func testHappyPathFlushPrecedesSubscribe() async throws {
        let timeline = TimelineRecorder()
        let facet = ControlledConversationsFacet(timeline: timeline)
        let capability = IntegrationTestLlmCapability(conversationsFacet: facet)
        let descriptor = ProviderDescriptor(
            id: UUID(),
            kind: .serverBacked,
            connectionType: .serverBacked
        )
        let session = LlmSession(
            descriptor: descriptor,
            capability: capability,
            policy: SessionPolicy(eventBufferLimit: 4),
            clock: ContinuousClock()
        )

        let conversationID = UUID()
        await session.enqueueConversationOperation(
            .create(id: conversationID, title: "Conversation")
        )

        let initialCursor = HistorySyncCursor(
            lastUpdatedAt: Date(timeIntervalSince1970: 1_700_000_000),
            lastMessageID: UUID()
        )
        let hydrateCursor = HistorySyncCursor(
            lastUpdatedAt: Date(timeIntervalSince1970: 1_700_000_100),
            lastMessageID: UUID()
        )
        let liveCursor = HistorySyncCursor(
            lastUpdatedAt: Date(timeIntervalSince1970: 1_700_000_200),
            lastMessageID: UUID()
        )

        let historyProvider = TestHistoryProvider(
            hydrateResult: [.cursorAdvanced(hydrateCursor)],
            timeline: timeline
        )
        let historyClient = ControlledHistorySyncStateClient(returning: initialCursor)

        let store = TestStore(initialState: ChatShellPrototype.State()) {
            ChatShellPrototype()
        } withDependencies: { dependencies in
            dependencies.historyProviderFactory = HistoryProviderFactory { _, _ in
                historyProvider
            }
            dependencies.historySyncStateClient = historyClient
        }

        let flushResult = try await session.performServerBackedLifecycle(
            attach: {
                await timeline.append("attach(h)")
            },
            hydrate: {
                await timeline.append("hydrate(h)")
            }
        )

        XCTAssertEqual(flushResult, .some(.completed))

        await store.send(.attach(conversationID: conversationID, descriptor: descriptor)) { state in
            state.conversationID = conversationID
            state.historyCursor = HistorySyncCursor()
            state.historyEvents = []
            state.historyError = nil
            state.isHistoryAttached = true
            state.isHistoryStreaming = true
        }

        XCTAssertEqual(store.state.conversationID, conversationID)
        XCTAssertEqual(store.state.historyCursor, HistorySyncCursor())
        XCTAssertEqual(store.state.historyEvents, [])
        XCTAssertNil(store.state.historyError)
        XCTAssertTrue(store.state.isHistoryAttached)
        XCTAssertTrue(store.state.isHistoryStreaming)

        await store.receive(.historyCursorLoaded(initialCursor)) { state in
            state.historyCursor = initialCursor
        }

        await store.receive(
            .historyHydrateResponse(.success([.cursorAdvanced(hydrateCursor)]))
        ) { state in
            state.historyEvents = [.cursorAdvanced(hydrateCursor)]
            state.historyCursor = hydrateCursor
            var projection = state.historyProjection
            projection.apply([.cursorAdvanced(hydrateCursor)])
            state.historyProjection = projection
        }

        await historyProvider.emitLive(.cursorAdvanced(liveCursor))

        await store.receive(.historyEvent(.cursorAdvanced(liveCursor))) { state in
            state.historyEvents.append(.cursorAdvanced(liveCursor))
            state.pendingCursor = liveCursor
        }

        await historyProvider.finish()

        await store.receive(.historyStreamCompleted) { state in
            state.isHistoryStreaming = false
            state.pendingCursor = liveCursor
        }

        let savedCursors = await historyClient.savedCursors()
        XCTAssertEqual(savedCursors.last, hydrateCursor)

        await store.send(.historyHydrateResponse(.success([.cursorAdvanced(liveCursor)]))) { state in
            state.historyEvents.append(.cursorAdvanced(liveCursor))
            state.historyCursor = liveCursor
            state.pendingCursor = nil
        }

        let confirmedCursors = await historyClient.savedCursors()
        XCTAssertEqual(confirmedCursors.last, liveCursor)

        let steps = await timeline.value()
        XCTAssertEqual(steps, ["attach(h)", "hydrate(h)", "flush(q)", "recompute(q)", "subscribe(h)"])

        await store.finish()
    }

    func testCancelAndReattachCancelsPreviousHistorySubscription() async throws {
        let timeline = TimelineRecorder()
        let facet = ControlledConversationsFacet(timeline: timeline)
        let capability = IntegrationTestLlmCapability(conversationsFacet: facet)
        let descriptor = ProviderDescriptor(
            id: UUID(),
            kind: .serverBacked,
            connectionType: .serverBacked
        )
        let session = LlmSession(
            descriptor: descriptor,
            capability: capability,
            policy: SessionPolicy(eventBufferLimit: 4),
            clock: ContinuousClock()
        )

        let conversationID = UUID()
        await session.enqueueConversationOperation(
            .create(id: conversationID, title: "Conversation")
        )

        let initialCursor = HistorySyncCursor(
            lastUpdatedAt: Date(timeIntervalSince1970: 1_700_100_000),
            lastMessageID: UUID()
        )
        let firstHydrateCursor = HistorySyncCursor(
            lastUpdatedAt: Date(timeIntervalSince1970: 1_700_100_100),
            lastMessageID: UUID()
        )
        let secondHydrateCursor = HistorySyncCursor(
            lastUpdatedAt: Date(timeIntervalSince1970: 1_700_200_100),
            lastMessageID: UUID()
        )
        let firstLiveCursor = HistorySyncCursor(
            lastUpdatedAt: Date(timeIntervalSince1970: 1_700_100_200),
            lastMessageID: UUID()
        )
        let secondLiveCursor = HistorySyncCursor(
            lastUpdatedAt: Date(timeIntervalSince1970: 1_700_200_200),
            lastMessageID: UUID()
        )

        let firstProvider = TestHistoryProvider(
            hydrateResult: [.cursorAdvanced(firstHydrateCursor)],
            timeline: timeline
        )
        let secondProvider = TestHistoryProvider(
            hydrateResult: [.cursorAdvanced(secondHydrateCursor)],
            timeline: timeline
        )
        let providerPool = HistoryProviderPool(providers: [firstProvider, secondProvider])
        let historyClient = ControlledHistorySyncStateClient(returning: initialCursor)

        let store = TestStore(initialState: ChatShellPrototype.State()) {
            ChatShellPrototype()
        } withDependencies: { dependencies in
            dependencies.historyProviderFactory = HistoryProviderFactory { _, _ in
                try await providerPool.next()
            }
            dependencies.historySyncStateClient = historyClient
        }

        await facet.resetForNextFlush()
        let firstFlush = try await session.performServerBackedLifecycle(
            attach: {
                await timeline.append("attach(h)")
            },
            hydrate: {
                await timeline.append("hydrate(h)")
            }
        )
        XCTAssertEqual(firstFlush, .some(.completed))

        await store.send(.attach(conversationID: conversationID, descriptor: descriptor)) { state in
            state.conversationID = conversationID
            state.historyCursor = HistorySyncCursor()
            state.historyEvents = []
            state.historyError = nil
            state.isHistoryAttached = true
            state.isHistoryStreaming = true
        }
        await store.receive(.historyCursorLoaded(initialCursor)) { state in
            state.historyCursor = initialCursor
        }
        await store.receive(
            .historyHydrateResponse(.success([.cursorAdvanced(firstHydrateCursor)]))
        ) { state in
            state.historyEvents = [.cursorAdvanced(firstHydrateCursor)]
            state.historyCursor = firstHydrateCursor
            var projection = state.historyProjection
            projection.apply([.cursorAdvanced(firstHydrateCursor)])
            state.historyProjection = projection
        }

        await firstProvider.emitLive(.cursorAdvanced(firstLiveCursor))
        await store.receive(.historyEvent(.cursorAdvanced(firstLiveCursor))) { state in
            state.historyEvents.append(.cursorAdvanced(firstLiveCursor))
            state.pendingCursor = firstLiveCursor
        }

        await session.enqueueConversationOperation(.edit(id: conversationID, title: "Rename"))
        await facet.resetForNextFlush()
        let secondFlush = try await session.performServerBackedLifecycle(
            attach: {
                await timeline.append("attach(h)")
            },
            hydrate: {
                await timeline.append("hydrate(h)")
            }
        )
        XCTAssertEqual(secondFlush, .some(.completed))

        await store.send(.attach(conversationID: conversationID, descriptor: descriptor)) { state in
            state.historyCursor = HistorySyncCursor()
            state.historyEvents = []
            state.historyError = nil
            state.isHistoryStreaming = true
        }
        await store.receive(.historyCursorLoaded(initialCursor)) { state in
            state.historyCursor = initialCursor
        }
        await store.receive(
            .historyHydrateResponse(.success([.cursorAdvanced(secondHydrateCursor)]))
        ) { state in
            state.historyEvents = [.cursorAdvanced(secondHydrateCursor)]
            state.historyCursor = secondHydrateCursor
            var projection = state.historyProjection
            projection.apply([.cursorAdvanced(secondHydrateCursor)])
            state.historyProjection = projection
        }

        let termination = await firstProvider.recordedTermination()
        XCTAssertEqual(termination, .cancelled)

        let recordedAfterTermination = store.state.historyEvents
        await firstProvider.emitLive(.cursorAdvanced(firstLiveCursor))
        await Task.yield()
        XCTAssertEqual(store.state.historyEvents, recordedAfterTermination)

        await secondProvider.emitLive(.cursorAdvanced(secondLiveCursor))
        await store.receive(.historyEvent(.cursorAdvanced(secondLiveCursor))) { state in
            state.historyEvents.append(.cursorAdvanced(secondLiveCursor))
            state.pendingCursor = secondLiveCursor
        }

        await secondProvider.finish()
        await store.receive(.historyStreamCompleted) { state in
            state.isHistoryStreaming = false
        }

        let steps = await timeline.value()
        XCTAssertEqual(
            steps,
            [
                "attach(h)",
                "hydrate(h)",
                "flush(q)",
                "recompute(q)",
                "subscribe(h)",
                "attach(h)",
                "hydrate(h)",
                "flush(q)",
                "recompute(q)",
                "subscribe(h)"
            ]
        )

        await store.finish()
    }

    func testFlushDelayPreventsEarlyHistorySubscribe() async throws {
        let timeline = TimelineRecorder()
        let facet = ControlledConversationsFacet(timeline: timeline)
        await facet.blockFlush()
        let capability = IntegrationTestLlmCapability(conversationsFacet: facet)
        let descriptor = ProviderDescriptor(
            id: UUID(),
            kind: .serverBacked,
            connectionType: .serverBacked
        )
        let session = LlmSession(
            descriptor: descriptor,
            capability: capability,
            policy: SessionPolicy(eventBufferLimit: 4),
            clock: ContinuousClock()
        )

        let conversationID = UUID()
        await session.enqueueConversationOperation(
            .create(id: conversationID, title: "Conversation")
        )

        let initialCursor = HistorySyncCursor(
            lastUpdatedAt: Date(timeIntervalSince1970: 1_800_000_000),
            lastMessageID: UUID()
        )
        let hydrateCursor = HistorySyncCursor(
            lastUpdatedAt: Date(timeIntervalSince1970: 1_800_000_100),
            lastMessageID: UUID()
        )
        let liveCursor = HistorySyncCursor(
            lastUpdatedAt: Date(timeIntervalSince1970: 1_800_000_200),
            lastMessageID: UUID()
        )

        let historyProvider = TestHistoryProvider(
            hydrateResult: [.cursorAdvanced(hydrateCursor)],
            timeline: timeline
        )
        let historyClient = ControlledHistorySyncStateClient(returning: initialCursor)

        let store = TestStore(initialState: ChatShellPrototype.State()) {
            ChatShellPrototype()
        } withDependencies: { dependencies in
            dependencies.historyProviderFactory = HistoryProviderFactory { _, _ in
                historyProvider
            }
            dependencies.historySyncStateClient = historyClient
        }

        let flushTask = Task<ConversationQueueFlushResult?, Error> {
            try await session.performServerBackedLifecycle(
                attach: {
                    await timeline.append("attach(h)")
                },
                hydrate: {
                    await timeline.append("hydrate(h)")
                }
            )
        }

        await Task.yield()
        let interimSteps = await timeline.value()
        XCTAssertEqual(interimSteps, ["attach(h)", "hydrate(h)"])

        await Task.yield()
        await Task.yield()

        let delayedSteps = await timeline.value()
        XCTAssertEqual(delayedSteps, ["attach(h)", "hydrate(h)"])

        await facet.allowFlush()
        let flushResult = try await flushTask.value
        XCTAssertEqual(flushResult, .some(.completed))

        await store.send(.attach(conversationID: conversationID, descriptor: descriptor)) { state in
            state.conversationID = conversationID
            state.historyCursor = HistorySyncCursor()
            state.historyEvents = []
            state.historyError = nil
            state.isHistoryAttached = true
            state.isHistoryStreaming = true
        }
        await store.receive(.historyCursorLoaded(initialCursor)) { state in
            state.historyCursor = initialCursor
        }
        await store.receive(
            .historyHydrateResponse(.success([.cursorAdvanced(hydrateCursor)]))
        ) { state in
            state.historyEvents = [.cursorAdvanced(hydrateCursor)]
            state.historyCursor = hydrateCursor
            var projection = state.historyProjection
            projection.apply([.cursorAdvanced(hydrateCursor)])
            state.historyProjection = projection
        }

        await historyProvider.emitLive(.cursorAdvanced(liveCursor))
        await store.receive(.historyEvent(.cursorAdvanced(liveCursor))) { state in
            state.historyEvents.append(.cursorAdvanced(liveCursor))
            state.pendingCursor = liveCursor
        }

        await historyProvider.finish()
        await store.receive(.historyStreamCompleted) { state in
            state.isHistoryStreaming = false
            state.pendingCursor = liveCursor
        }

        let steps = await timeline.value()
        XCTAssertEqual(steps, ["attach(h)", "hydrate(h)", "flush(q)", "recompute(q)", "subscribe(h)"])

        await store.finish()
    }

    func testFlushFailureSkipsSubscribeAndLogsWarning() async throws {
        let timeline = TimelineRecorder()
        let facet = ControlledConversationsFacet(timeline: timeline)
        await facet.setResults([.failure(RootTestError.flushFailed)])
        let recorder = LogRecorder()
        let logger = Logger(label: "Sessions.Queue.RootTests") { _ in
            TestLogHandler(recorder: recorder)
        }
        let capability = IntegrationTestLlmCapability(conversationsFacet: facet)
        let descriptor = ProviderDescriptor(
            id: UUID(),
            kind: .serverBacked,
            connectionType: .serverBacked
        )
        let retry = SessionPolicy.RetryPolicy(step: .zero, maximumDelay: .zero, maximumAttempts: 1)
        let policy = SessionPolicy(eventBufferLimit: 4, retryPolicy: retry)
        let session = LlmSession(
            descriptor: descriptor,
            capability: capability,
            policy: policy,
            clock: ContinuousClock(),
            logger: logger
        )

        let conversationID = UUID()
        await session.enqueueConversationOperation(
            .create(id: conversationID, title: "Conversation")
        )

        let initialCursor = HistorySyncCursor()
        let historyProvider = TestHistoryProvider(hydrateResult: [], timeline: timeline)
        let historyClient = ControlledHistorySyncStateClient(returning: initialCursor)

        let store = TestStore(initialState: ChatShellPrototype.State()) {
            ChatShellPrototype()
        } withDependencies: { dependencies in
            dependencies.historyProviderFactory = HistoryProviderFactory { _, _ in
                historyProvider
            }
            dependencies.historySyncStateClient = historyClient
        }

        let flushResult = try await session.performServerBackedLifecycle(
            attach: {
                await timeline.append("attach(h)")
            },
            hydrate: {
                await timeline.append("hydrate(h)")
            }
        )

        XCTAssertEqual(flushResult, .some(.stalled))

        let steps = await timeline.value()
        XCTAssertEqual(steps, ["attach(h)", "hydrate(h)"])

        let warnings = recorder.snapshot().filter { record in
            record.level == .warning
        }
        XCTAssertTrue(
            warnings.contains(where: { record in
                record.message.contains("Conversation operation retries exhausted")
            })
        )

        await store.finish()
    }

    func testReattachAfterFailureRecoversAndSubscribes() async throws {
        let timeline = TimelineRecorder()
        let facet = ControlledConversationsFacet(timeline: timeline)
        await facet.setResults([.failure(RootTestError.flushFailed)])
        let capability = IntegrationTestLlmCapability(conversationsFacet: facet)
        let descriptor = ProviderDescriptor(
            id: UUID(),
            kind: .serverBacked,
            connectionType: .serverBacked
        )
        let retry = SessionPolicy.RetryPolicy(step: .zero, maximumDelay: .zero, maximumAttempts: 1)
        let policy = SessionPolicy(eventBufferLimit: 4, retryPolicy: retry)
        let session = LlmSession(
            descriptor: descriptor,
            capability: capability,
            policy: policy,
            clock: ContinuousClock()
        )

        let conversationID = UUID()
        await session.enqueueConversationOperation(
            .create(id: conversationID, title: "Conversation")
        )

        let initialCursor = HistorySyncCursor(
            lastUpdatedAt: Date(timeIntervalSince1970: 1_900_000_000),
            lastMessageID: UUID()
        )
        let hydrateCursor = HistorySyncCursor(
            lastUpdatedAt: Date(timeIntervalSince1970: 1_900_000_100),
            lastMessageID: UUID()
        )
        let liveCursor = HistorySyncCursor(
            lastUpdatedAt: Date(timeIntervalSince1970: 1_900_000_200),
            lastMessageID: UUID()
        )

        let historyProvider = TestHistoryProvider(
            hydrateResult: [.cursorAdvanced(hydrateCursor)],
            timeline: timeline
        )
        let historyClient = ControlledHistorySyncStateClient(returning: initialCursor)

        let store = TestStore(initialState: ChatShellPrototype.State()) {
            ChatShellPrototype()
        } withDependencies: { dependencies in
            dependencies.historyProviderFactory = HistoryProviderFactory { _, _ in
                historyProvider
            }
            dependencies.historySyncStateClient = historyClient
        }

        let firstResult = try await session.performServerBackedLifecycle(
            attach: {
                await timeline.append("attach(h)")
            },
            hydrate: {
                await timeline.append("hydrate(h)")
            }
        )
        XCTAssertEqual(firstResult, .some(.stalled))

        await session.enqueueConversationOperation(.edit(id: conversationID, title: "Retry"))
        await facet.resetForNextFlush()
        let secondResult = try await session.performServerBackedLifecycle(
            attach: {
                await timeline.append("attach(h)")
            },
            hydrate: {
                await timeline.append("hydrate(h)")
            }
        )
        XCTAssertEqual(secondResult, .some(.completed))

        await store.send(.attach(conversationID: conversationID, descriptor: descriptor)) { state in
            state.conversationID = conversationID
            state.historyCursor = HistorySyncCursor()
            state.historyEvents = []
            state.historyError = nil
            state.isHistoryAttached = true
            state.isHistoryStreaming = true
        }
        await store.receive(.historyCursorLoaded(initialCursor)) { state in
            state.historyCursor = initialCursor
        }
        await store.receive(
            .historyHydrateResponse(.success([.cursorAdvanced(hydrateCursor)]))
        ) { state in
            state.historyEvents = [.cursorAdvanced(hydrateCursor)]
            state.historyCursor = hydrateCursor
            var projection = state.historyProjection
            projection.apply([.cursorAdvanced(hydrateCursor)])
            state.historyProjection = projection
        }

        await historyProvider.emitLive(.cursorAdvanced(liveCursor))
        await store.receive(.historyEvent(.cursorAdvanced(liveCursor))) { state in
            state.historyEvents.append(.cursorAdvanced(liveCursor))
            state.pendingCursor = liveCursor
            // Do not modify historyCursor or projection on live; wait for hydrate confirmation
        }

        await historyProvider.finish()
        await store.receive(.historyStreamCompleted) { state in
            state.isHistoryStreaming = false
            // Keep pending until snapshot confirms
            state.pendingCursor = liveCursor
        }

        // Snapshot confirmation echoes the latest live cursor; promote here
        await store.send(.historyHydrateResponse(.success([.cursorAdvanced(liveCursor)]))) { state in
            state.historyEvents.append(.cursorAdvanced(liveCursor))
            state.historyCursor = liveCursor
            state.pendingCursor = nil
            var projection = state.historyProjection
            projection.apply([.cursorAdvanced(liveCursor)])
            state.historyProjection = projection
        }

        let steps = await timeline.value()
        let lastSequence = Array(steps.suffix(5))
        XCTAssertEqual(lastSequence, ["attach(h)", "hydrate(h)", "flush(q)", "recompute(q)", "subscribe(h)"])

        await store.finish()
    }
}

private actor TimelineRecorder {
    private var steps: [String]

    init(steps: [String] = []) {
        self.steps = steps
    }

    func append(_ step: String) {
        steps.append(step)
    }

    func value() -> [String] {
        steps
    }
}

private actor ControlledConversationsFacet: LlmConversationsFacet {
    private let timeline: TimelineRecorder?
    private var gate: OperationGate
    private var results: [Result<Void, Error>]
    private var recordedOperations: [ConversationOp]
    private var hasLoggedFlush: Bool
    init(timeline: TimelineRecorder?) {
        self.timeline = timeline
        gate = OperationGate()
        results = []
        recordedOperations = []
        hasLoggedFlush = false
    }

    func blockFlush() async {
        await gate.block()
    }

    func allowFlush() async {
        await gate.allow()
    }

    func setResults(_ results: [Result<Void, Error>]) {
        self.results = results
    }

    func resetForNextFlush() {
        hasLoggedFlush = false
    }

    func operations() -> [ConversationOp] {
        recordedOperations
    }

    func recomputeActiveQueues() async {
        if let timeline {
            await timeline.append("recompute(q)")
        }
    }

    func createConversation(id: UUID, title: String?) async throws {
        try await perform(.create(id: id, title: title))
    }

    func editConversation(id: UUID, title: String?) async throws {
        try await perform(.edit(id: id, title: title))
    }

    func deleteConversation(id: UUID) async throws {
        try await perform(.delete(id: id))
    }

    private func perform(_ operation: ConversationOp) async throws {
        await gate.waitIfBlocked()
        let result = results.isEmpty ? Result<Void, Error>.success(()) : results.removeFirst()
        switch result {
        case .success:
            recordedOperations.append(operation)
            if hasLoggedFlush == false {
                hasLoggedFlush = true
                if let timeline {
                    await timeline.append("flush(q)")
                }
            }
        case let .failure(error):
            throw error
        }
    }
}

private actor OperationGate {
    private var isBlocked: Bool
    private var waiters: [CheckedContinuation<Void, Never>]

    init(isBlocked: Bool = false, waiters: [CheckedContinuation<Void, Never>] = []) {
        self.isBlocked = isBlocked
        self.waiters = waiters
    }

    func block() {
        isBlocked = true
    }

    func allow() {
        if waiters.isEmpty {
            isBlocked = false
        } else {
            let continuation = waiters.removeFirst()
            continuation.resume(returning: ())
        }
    }

    func waitIfBlocked() async {
        guard isBlocked else { return }

        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            waiters.append(continuation)
        }
    }
}

private struct IntegrationTestLlmCapability: LlmCapability {
    var modelProvisioning: ModelProvisioning? { nil }
    var conversationsFacet: LlmConversationsFacet?
    private let eventsStream: AsyncStream<LlmSessionEvent>

    init(conversationsFacet: LlmConversationsFacet) {
        self.conversationsFacet = conversationsFacet
        eventsStream = AsyncStream { continuation in
            continuation.finish()
        }
    }

    func listModels(_ request: LlmModelListRequest) async throws {
        _ = request
    }

    func createResponse(_ request: LlmInferenceRequest) async throws {
        _ = request
    }

    func cancelResponse(_ cancellation: LlmResponseCancellation) async throws {
        _ = cancellation
    }

    func events() -> AsyncStream<LlmSessionEvent> {
        eventsStream
    }
}

private actor TestHistoryProvider: HistoryProvider {
    private let hydrateResult: [HistorySyncEvent]
    private let timeline: TimelineRecorder?
    private var continuation: AsyncStream<HistorySyncEvent>.Continuation?
    private var termination: AsyncStream<HistorySyncEvent>.Continuation.Termination?

    init(hydrateResult: [HistorySyncEvent], timeline: TimelineRecorder?) {
        self.hydrateResult = hydrateResult
        self.timeline = timeline
    }

    func hydrate(since cursor: HistorySyncCursor) async throws -> [HistorySyncEvent] {
        _ = cursor
        return hydrateResult
    }

    func events() async -> AsyncStream<HistorySyncEvent> {
        if let timeline {
            await timeline.append("subscribe(h)")
        }
        let pair = AsyncStream<HistorySyncEvent>.makeStream()
        continuation = pair.continuation
        pair.continuation.onTermination = { [weak self] termination in
            guard let self else { return }
            Task<Void, Never> {
                await self.recordTermination(termination)
            }
        }
        return pair.stream
    }

    func emitLive(_ event: HistorySyncEvent) async {
        continuation?.yield(event)
    }

    func finish() async {
        continuation?.finish()
    }

    func recordedTermination() async -> AsyncStream<HistorySyncEvent>.Continuation.Termination? {
        termination
    }

    private func recordTermination(_ termination: AsyncStream<HistorySyncEvent>.Continuation.Termination?) async {
        self.termination = termination
    }
}

private actor ControlledHistorySyncStateClient: HistorySyncStateClientType {
    private let initialCursor: HistorySyncCursor
    private var saved: [HistorySyncCursor]

    init(returning initialCursor: HistorySyncCursor) {
        self.initialCursor = initialCursor
        saved = []
    }

    func loadCursor(for conversationID: UUID) async -> HistorySyncCursor {
        _ = conversationID
        return initialCursor
    }

    func saveCursor(_ cursor: HistorySyncCursor, for conversationID: UUID) async throws {
        _ = conversationID
        saved.append(cursor)
    }

    func removeCursor(for conversationID: UUID) async throws {
        _ = conversationID
    }

    func resetState() async throws {}

    func savedCursors() async -> [HistorySyncCursor] {
        saved
    }
}

private actor HistoryProviderPool {
    private var providers: [TestHistoryProvider]

    init(providers: [TestHistoryProvider]) {
        self.providers = providers
    }

    func next() throws -> TestHistoryProvider {
        guard providers.isEmpty == false else {
            throw RootTestError.exhaustedProviders
        }
        return providers.removeFirst()
    }
}

private enum RootTestError: Error {
    case flushFailed
    case exhaustedProviders
}

private final class LogRecorder: @unchecked Sendable {
    private var records: [LogRecord]
    private let lock: NSLock

    init(records: [LogRecord] = [], lock: NSLock = NSLock()) {
        self.records = records
        self.lock = lock
    }

    func append(_ record: LogRecord) {
        lock.lock()
        records.append(record)
        lock.unlock()
    }

    func snapshot() -> [LogRecord] {
        lock.lock()
        let current = records
        lock.unlock()
        return current
    }
}

private struct LogRecord {
    var level: Logger.Level
    var message: String
    var metadata: Logger.Metadata
}

private struct TestLogHandler: LogHandler {
    var metadata: Logger.Metadata
    var logLevel: Logger.Level
    private let recorder: LogRecorder

    init(
        metadata: Logger.Metadata = [:],
        logLevel: Logger.Level = .trace,
        recorder: LogRecorder
    ) {
        self.metadata = metadata
        self.logLevel = logLevel
        self.recorder = recorder
    }

    subscript(metadataKey metadataKey: String) -> Logger.Metadata.Value? {
        get { metadata[metadataKey] }
        set { metadata[metadataKey] = newValue }
    }

    func log(
        level: Logger.Level,
        message: Logger.Message,
        metadata: Logger.Metadata?,
        source: String,
        file: String,
        function: String,
        line: UInt
    ) {
        _ = (source, file, function, line)
        var combined = self.metadata
        if let metadata {
            combined.merge(metadata) { _, new in new }
        }
        let record = LogRecord(
            level: level,
            message: String(describing: message),
            metadata: combined
        )
        recorder.append(record)
    }
}
