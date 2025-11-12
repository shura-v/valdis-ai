import Dependencies
import Logging
import XCTest
@testable import Valdis

final class HistoryClientStateTests: XCTestCase {
    private var storage: Storage!
    private var historyStateRepo: HistoryStateRepo!
    private var historySyncStateClient: HistorySyncStateClient!
    private let logger = Logger(label: "HistoryClientStateTests")

    override func setUpWithError() throws {
        try super.setUpWithError()
        storage = try Storage.makeInMemoryTestStorage()
        historyStateRepo = storage.historyState
        historySyncStateClient = HistorySyncStateClient(historyStateRepo: historyStateRepo, logger: logger)
    }

    override func tearDownWithError() throws {
        historySyncStateClient = nil
        historyStateRepo = nil
        storage = nil
        try super.tearDownWithError()
    }

    func testStateReflectsPersistedInitialSyncFlag() async throws {
        let conversationID = UUID()
        let stubSessions = CapabilitySessionsClient(
            current: { _ in nil },
            observeStream: { _, _ in AsyncStream { continuation in continuation.finish() } },
            observeHistory: { _ in AsyncStream { continuation in continuation.finish() } },
            withLlmSession: { _ in },
            withLlmLease: { _ in },
            withSttSession: { _, _ in },
            withTtsSession: { _, _ in },
            withHistorySession: { _ in },
        historySessionSnapshot: { nil },
        addBeforeDisconnectHook: { _, _ in nil },
        removeBeforeDisconnectHook: { _ in },
        updateSelection: { _ in },
        reset: { _ in },
        updateInventory: { _, _ in },
        refreshInventory: { _ in }
    )

        let makeHistoryClient: () -> HistoryClient = {
            withDependencies {
                $0.historySyncStateClient = self.historySyncStateClient
                $0.capabilitySessions = stubSessions
                $0.messages = .testValue
                $0.storageClient = .unimplemented
            } operation: {
                HistoryClient.live(logger: self.logger)
            }
        }

        let initialClient = makeHistoryClient()
        let initialState = await initialClient.state(conversationID)
        XCTAssertFalse(initialState.hasCompletedInitialSync)

        try await historySyncStateClient.markInitialSyncCompleted(for: conversationID)

        let rehydratedClient = makeHistoryClient()
        let rehydratedState = await rehydratedClient.state(conversationID)
        XCTAssertTrue(rehydratedState.hasCompletedInitialSync)
    }

    func testDoesNotReplayBeforeInitialSyncCompletes() async throws {
        let conversationID = UUID()
        let now = Date()

        try await storage.conversations.create(
            id: conversationID,
            title: nil,
            createdAt: now,
            state: .idle
        )

        let userMessage = MessageSnapshot(
            id: UUID(),
            conversationId: conversationID,
            seq: 1,
            role: .user,
            text: "Hello",
            createdAt: now,
            updatedAt: now
        )

        try await storage.messages.upsert(userMessage)

        let provider = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .serverBacked,
            label: "History",
            baseURL: "https://example.com"
        )

        let connectionID = UUID()
        let sessionHolder = SessionStateHolder()
        let stream = AsyncStream<SessionState>.makeStream()
        let continuation = stream.continuation

        let transportRecorder = HistoryTransportRecorder()
        let transport = TestTransportConnection(recorder: transportRecorder)
        let historySession = HistorySession(mode: .sharedWithLlm, transport: transport)

        let capabilitySessions = CapabilitySessionsClient(
            current: { capability in
                guard capability == .llm else { return nil }
                return await sessionHolder.get()
            },
            observeStream: { capability, _ in
                guard capability == .llm else {
                    return AsyncStream { continuation in continuation.finish() }
                }
                return stream.stream
            },
            observeHistory: { _ in stream.stream },
            withLlmSession: { _ in },
            withLlmLease: { _ in },
            withSttSession: { _, _ in },
            withTtsSession: { _, _ in },
            withHistorySession: { body in
                await body(historySession)
            },
        historySessionSnapshot: { historySession },
        addBeforeDisconnectHook: { _, _ in nil },
        removeBeforeDisconnectHook: { _ in },
        updateSelection: { _ in },
        reset: { _ in },
        updateInventory: { _, _ in },
        refreshInventory: { _ in }
    )

        let historyClient = withDependencies {
            $0.historySyncStateClient = historySyncStateClient
            $0.capabilitySessions = capabilitySessions
            $0.storageClient = .live(storage: storage)
            $0.messages = .live(repo: storage.messages)
        } operation: {
            HistoryClient.live(logger: logger)
        }

        _ = await historyClient.state(conversationID)

        let connectedState = SessionState(
            capability: .llm,
            connectionId: connectionID,
            provider: provider,
            phase: .connected,
            lastTransitionAt: now,
            failure: nil
        )

        await sessionHolder.set(connectedState)
        continuation.yield(connectedState)
        try await Task.sleep(nanoseconds: 50_000_000)

        let disconnectingState = SessionState(
            capability: .llm,
            connectionId: connectionID,
            provider: provider,
            phase: .disconnecting,
            lastTransitionAt: now.addingTimeInterval(1),
            failure: SessionFailure(reason: .networkLost, message: nil, occurredAt: now.addingTimeInterval(1))
        )

        await sessionHolder.set(disconnectingState)
        continuation.yield(disconnectingState)
        try await Task.sleep(nanoseconds: 50_000_000)

        let reconnectedState = SessionState(
            capability: .llm,
            connectionId: connectionID,
            provider: provider,
            phase: .connected,
            lastTransitionAt: now.addingTimeInterval(2),
            failure: nil
        )

        await sessionHolder.set(reconnectedState)
        continuation.yield(reconnectedState)
        try await Task.sleep(nanoseconds: 100_000_000)

        continuation.finish()

        _ = historyClient // keep strong reference during async work

        let replayEvents = await transportRecorder.items()
        XCTAssertTrue(replayEvents.isEmpty)

        let responseEvents = await transportRecorder.responses()
        XCTAssertTrue(responseEvents.isEmpty)
    }

    func testReplaySendsConversationItemsOnReconnect() async throws {
        let conversationID = UUID()
        let now = Date()

        try await storage.conversations.create(
            id: conversationID,
            title: nil,
            createdAt: now,
            state: .idle
        )

        let userMessage = MessageSnapshot(
            id: UUID(),
            conversationId: conversationID,
            seq: 1,
            role: .user,
            text: "Hello",
            createdAt: now,
            updatedAt: now
        )

        let assistantMessage = MessageSnapshot(
            id: UUID(),
            conversationId: conversationID,
            seq: 2,
            role: .assistant,
            text: "Hi there",
            createdAt: now,
            updatedAt: now
        )

        try await storage.messages.upsert(userMessage)
        try await storage.messages.upsert(assistantMessage)

        try await historySyncStateClient.markInitialSyncCompleted(for: conversationID)

        let provider = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .serverBacked,
            label: "History",
            baseURL: "https://example.com"
        )

        let connectionID = UUID()
        let sessionHolder = SessionStateHolder()
        let stream = AsyncStream<SessionState>.makeStream()
        let continuation = stream.continuation

        let transportRecorder = HistoryTransportRecorder()
        let transport = TestTransportConnection(recorder: transportRecorder)
        let historySession = HistorySession(mode: .sharedWithLlm, transport: transport)

        let capabilitySessions = CapabilitySessionsClient(
            current: { capability in
                guard capability == .llm else { return nil }
                return await sessionHolder.get()
            },
            observeStream: { capability, _ in
                guard capability == .llm else {
                    return AsyncStream { continuation in continuation.finish() }
                }
                return stream.stream
            },
            observeHistory: { _ in stream.stream },
            withLlmSession: { _ in },
            withLlmLease: { _ in },
            withSttSession: { _, _ in },
            withTtsSession: { _, _ in },
            withHistorySession: { body in
                await body(historySession)
            },
        historySessionSnapshot: { historySession },
        addBeforeDisconnectHook: { _, _ in nil },
        removeBeforeDisconnectHook: { _ in },
        updateSelection: { _ in },
        reset: { _ in },
        updateInventory: { _, _ in },
        refreshInventory: { _ in }
    )

        let historyClient = withDependencies {
            $0.historySyncStateClient = historySyncStateClient
            $0.capabilitySessions = capabilitySessions
            $0.storageClient = .live(storage: storage)
            $0.messages = .live(repo: storage.messages)
        } operation: {
            HistoryClient.live(logger: logger)
        }

        _ = await historyClient.state(conversationID)

        let connectedState = SessionState(
            capability: .llm,
            connectionId: connectionID,
            provider: provider,
            phase: .connected,
            lastTransitionAt: now,
            failure: nil
        )

        await sessionHolder.set(connectedState)
        continuation.yield(connectedState)
        try await Task.sleep(nanoseconds: 50_000_000)

        let disconnectingState = SessionState(
            capability: .llm,
            connectionId: connectionID,
            provider: provider,
            phase: .disconnecting,
            lastTransitionAt: now.addingTimeInterval(1),
            failure: SessionFailure(reason: .networkLost, message: nil, occurredAt: now.addingTimeInterval(1))
        )

        await sessionHolder.set(disconnectingState)
        continuation.yield(disconnectingState)
        try await Task.sleep(nanoseconds: 50_000_000)

        let reconnectedState = SessionState(
            capability: .llm,
            connectionId: connectionID,
            provider: provider,
            phase: .connected,
            lastTransitionAt: now.addingTimeInterval(2),
            failure: nil
        )

        await sessionHolder.set(reconnectedState)
        continuation.yield(reconnectedState)
        try await Task.sleep(nanoseconds: 100_000_000)

        continuation.finish()

        _ = historyClient // keep strong reference during async work

        let replayEvents = await transportRecorder.items()
        XCTAssertFalse(replayEvents.isEmpty)
        let replay = try XCTUnwrap(replayEvents.last)
        XCTAssertEqual(replay.conversation_id, conversationID)
        XCTAssertEqual(replay.items.count, 1)
        XCTAssertEqual(replay.items.first?.id, userMessage.id)
        XCTAssertEqual(replay.items.first?.text, userMessage.text)

        let responseEvents = await transportRecorder.responses()
        XCTAssertTrue(responseEvents.isEmpty)
    }

    func testSyncWaitsForHistoryTransportBeforeDispatch() async throws {
        let conversationID = UUID()
        let now = Date()

        try await storage.conversations.create(
            id: conversationID,
            title: nil,
            createdAt: now,
            state: .idle
        )

        let sessionHolder = SessionStateHolder()
        let historySessionHolder = HistorySessionHolder()
        let stream = AsyncStream<SessionState>.makeStream()
        let continuation = stream.continuation

        let transportRecorder = HistoryTransportRecorder()
        let transport = HistorySyncTransportConnection(recorder: transportRecorder)

        let provider = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .serverBacked,
            label: "History",
            baseURL: "wss://example.com"
        )

        let connectionID = UUID()
        let connectedState = SessionState(
            capability: .llm,
            connectionId: connectionID,
            provider: provider,
            phase: .connected,
            lastTransitionAt: now,
            failure: nil
        )

        await sessionHolder.set(connectedState)
        continuation.yield(connectedState)

        let capabilitySessions = CapabilitySessionsClient(
            current: { capability in
                guard capability == .llm else { return nil }
                return await sessionHolder.get()
            },
            observeStream: { capability, _ in
                guard capability == .llm else {
                    return AsyncStream { continuation in continuation.finish() }
                }
                return stream.stream
            },
            observeHistory: { _ in stream.stream },
            withLlmSession: { _ in },
            withLlmLease: { _ in },
            withSttSession: { _, _ in },
            withTtsSession: { _, _ in },
            withHistorySession: { body in
                if let session = await historySessionHolder.get() {
                    await body(session)
                }
            },
            historySessionSnapshot: {
                await historySessionHolder.get()
            },
            addBeforeDisconnectHook: { _, _ in nil },
            removeBeforeDisconnectHook: { _ in },
            updateSelection: { _ in },
            reset: { _ in },
            updateInventory: { _, _ in },
            refreshInventory: { _ in }
        )

        let historyClient = withDependencies {
            $0.historySyncStateClient = historySyncStateClient
            $0.capabilitySessions = capabilitySessions
            $0.storageClient = .live(storage: storage)
            $0.messages = .live(repo: storage.messages)
        } operation: {
            HistoryClient.live(logger: logger)
        }

        let syncTask = Task { await historyClient.syncConversation(conversationID) }

        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertFalse(syncTask.isCancelled)

        await historySessionHolder.set(HistorySession(mode: .sharedWithLlm, transport: transport))
        continuation.yield(connectedState)
        try await Task.sleep(nanoseconds: 50_000_000)
        continuation.finish()

        let status = await syncTask.value
        XCTAssertEqual(status, .success)
    }

    func testSyncCancellationWhileWaitingDoesNotFailConversation() async throws {
        let conversationID = UUID()
        let now = Date()

        try await storage.conversations.create(
            id: conversationID,
            title: nil,
            createdAt: now,
            state: .idle
        )

        let sessionHolder = SessionStateHolder()
        let historySessionHolder = HistorySessionHolder()
        let stream = AsyncStream<SessionState>.makeStream()
        let continuation = stream.continuation

        let provider = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .serverBacked,
            label: "History",
            baseURL: "wss://example.com"
        )

        let connectionID = UUID()
        let connectedState = SessionState(
            capability: .llm,
            connectionId: connectionID,
            provider: provider,
            phase: .connected,
            lastTransitionAt: now,
            failure: nil
        )

        await sessionHolder.set(connectedState)
        continuation.yield(connectedState)

        let capabilitySessions = CapabilitySessionsClient(
            current: { capability in
                guard capability == .llm else { return nil }
                return await sessionHolder.get()
            },
            observeStream: { capability, _ in
                guard capability == .llm else {
                    return AsyncStream { continuation in continuation.finish() }
                }
                return stream.stream
            },
            observeHistory: { _ in stream.stream },
            withLlmSession: { _ in },
            withLlmLease: { _ in },
            withSttSession: { _, _ in },
            withTtsSession: { _, _ in },
            withHistorySession: { body in
                if let session = await historySessionHolder.get() {
                    await body(session)
                }
            },
            historySessionSnapshot: {
                await historySessionHolder.get()
            },
            addBeforeDisconnectHook: { _, _ in nil },
            removeBeforeDisconnectHook: { _ in },
            updateSelection: { _ in },
            reset: { _ in },
            updateInventory: { _, _ in },
            refreshInventory: { _ in }
        )

        let historyClient = withDependencies {
            $0.historySyncStateClient = historySyncStateClient
            $0.capabilitySessions = capabilitySessions
            $0.storageClient = .live(storage: storage)
            $0.messages = .live(repo: storage.messages)
        } operation: {
            HistoryClient.live(logger: logger)
        }

        let syncTask = Task { await historyClient.syncConversation(conversationID) }

        try await Task.sleep(nanoseconds: 50_000_000)
        syncTask.cancel()

        let status = await syncTask.value
        XCTAssertEqual(status, .skipped)

        let pipelineState = await historyClient.state(conversationID)
        XCTAssertEqual(pipelineState.phase, .waitingForSession)
    }
}

private actor SessionStateHolder {
    private var state: SessionState?

    func set(_ newState: SessionState?) {
        state = newState
    }

    func get() -> SessionState? {
        state
    }
}

actor HistoryTransportRecorder {
    private var itemEvents: [ConversationItemsCreateEvent] = []
    private var responseEvents: [ConversationResponseCreateEvent] = []

    func record(_ command: TransportCommand) {
        guard case let .realtime(envelope) = command.payload else { return }
        if let items = envelope.decode(ConversationItemsCreateEvent.self) {
            itemEvents.append(items)
        } else if let response = envelope.decode(ConversationResponseCreateEvent.self) {
            responseEvents.append(response)
        }
    }

    func items() -> [ConversationItemsCreateEvent] {
        itemEvents
    }

    func responses() -> [ConversationResponseCreateEvent] {
        responseEvents
    }
}

actor TestTransportConnection: TransportConnection {
    nonisolated let policy: SessionPolicy
    private let recorder: HistoryTransportRecorder

    init(policy: SessionPolicy = SessionPolicy(), recorder: HistoryTransportRecorder) {
        self.policy = policy
        self.recorder = recorder
    }

    func send(_ command: TransportCommand) async throws {
        await recorder.record(command)
    }

    nonisolated func events() -> AsyncStream<RealtimeSessionEvent> {
        AsyncStream { continuation in
            continuation.finish()
        }
    }

    nonisolated func provisioningEvents() -> AsyncStream<ProvisionEvent> {
        AsyncStream { continuation in
            continuation.finish()
        }
    }

    nonisolated func cancel(id: TransportCancellation) {}

    nonisolated func shutdown() async {}
}

actor HistorySyncTransportConnection: TransportConnection {
    nonisolated let policy: SessionPolicy
    private let recorder: HistoryTransportRecorder
    private let eventStream: AsyncStream<RealtimeSessionEvent>
    private let eventContinuation: AsyncStream<RealtimeSessionEvent>.Continuation

    init(policy: SessionPolicy = SessionPolicy(), recorder: HistoryTransportRecorder) {
        self.policy = policy
        self.recorder = recorder
        let stream = AsyncStream<RealtimeSessionEvent>.makeStream()
        self.eventStream = stream.stream
        self.eventContinuation = stream.continuation
    }

    func send(_ command: TransportCommand) async throws {
        await recorder.record(command)
        guard
            case let .realtime(envelope) = command.payload,
            envelope.type == .historySyncRequest,
            let request = envelope.decode(HistorySyncRequestEvent.self)
        else {
            return
        }

        let response = HistorySyncResponseEvent(
            request_id: request.request_id,
            conversation_id: request.conversation_id,
            cursor: request.cursor,
            messages: []
        )
        let responseEnvelope = try RealtimeEventEnvelope(response)
        eventContinuation.yield(.message(responseEnvelope))
        eventContinuation.finish()
    }

    nonisolated func events() -> AsyncStream<RealtimeSessionEvent> {
        eventStream
    }

    nonisolated func provisioningEvents() -> AsyncStream<ProvisionEvent> {
        AsyncStream { continuation in
            continuation.finish()
        }
    }

    nonisolated func cancel(id _: TransportCancellation) {}

    nonisolated func shutdown() async {}
}

private actor HistorySessionHolder {
    private var session: HistorySession?

    func set(_ newValue: HistorySession?) {
        session = newValue
    }

    func get() -> HistorySession? {
        session
    }
}
