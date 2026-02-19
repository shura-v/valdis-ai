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
            withSttSession: { _ in },
            withTtsSession: { _ in },
            withHistorySession: { _ in },
            historySessionSnapshot: { nil },
            updateInventory: { _, _ in },
            refreshInventory: { _ in },
            ensurePersistentConnections: { }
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

    func testDoesNotAutoRespondBeforeInitialSyncCompletes() async throws {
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
            withSttSession: { _ in },
            withTtsSession: { _ in },
            withHistorySession: { body in
                await body(historySession)
            },
            historySessionSnapshot: { historySession },
            updateInventory: { _, _ in },
            refreshInventory: { _ in },
            ensurePersistentConnections: { }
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
            provider: provider,
            phase: .connected,
            failure: nil
        )

        await sessionHolder.set(connectedState)
        continuation.yield(connectedState)
        try await Task.sleep(nanoseconds: 50_000_000)

        let disconnectingState = SessionState(
            capability: .llm,
            provider: provider,
            phase: .disconnecting,
            failure: SessionFailure(reason: .networkLost, message: nil, occurredAt: now.addingTimeInterval(1))
        )

        await sessionHolder.set(disconnectingState)
        continuation.yield(disconnectingState)
        try await Task.sleep(nanoseconds: 50_000_000)

        let reconnectedState = SessionState(
            capability: .llm,
            provider: provider,
            phase: .connected,
            failure: nil
        )

        await sessionHolder.set(reconnectedState)
        continuation.yield(reconnectedState)
        try await Task.sleep(nanoseconds: 100_000_000)

        continuation.finish()

        _ = historyClient // keep strong reference during async work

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

        let connectedState = SessionState(
            capability: .llm,
            provider: provider,
            phase: .connected,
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
            withSttSession: { _ in },
            withTtsSession: { _ in },
            withHistorySession: { body in
                if let session = await historySessionHolder.get() {
                    await body(session)
                }
            },
            historySessionSnapshot: {
                await historySessionHolder.get()
            },
            updateInventory: { _, _ in },
            refreshInventory: { _ in },
            ensurePersistentConnections: { }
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
        XCTAssertEqual(status, HistorySyncStatus.success)
    }

    func testSyncDoesNotIncludeMessagesAtOrBeforeCursor() async throws {
        let conversationID = UUID()
        let now = Date()

        try await storage.conversations.create(
            id: conversationID,
            title: nil,
            createdAt: now,
            state: .idle
        )

        let messageID = UUID()
        let syncedMessage = MessageSnapshot(
            id: messageID,
            conversationId: conversationID,
            seq: 1,
            isDeleted: false,
            role: .user,
            text: "offline note",
            createdAt: now,
            updatedAt: now
        )
        try await storage.messages.upsert(syncedMessage)
        try await historySyncStateClient.saveCursor(
            HistorySyncCursor(lastUpdatedAt: now, lastMessageID: messageID),
            for: conversationID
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

        let connectedState = SessionState(
            capability: .llm,
            provider: provider,
            phase: .connected,
            failure: nil
        )

        await sessionHolder.set(connectedState)
        continuation.yield(connectedState)

        let transportRecorder = HistoryTransportRecorder()
        let transport = HistorySyncTransportConnection(recorder: transportRecorder)
        await historySessionHolder.set(HistorySession(mode: .sharedWithLlm, transport: transport))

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
            withSttSession: { _ in },
            withTtsSession: { _ in },
            withHistorySession: { body in
                if let session = await historySessionHolder.get() {
                    await body(session)
                }
            },
            historySessionSnapshot: {
                await historySessionHolder.get()
            },
            updateInventory: { _, _ in },
            refreshInventory: { _ in },
            ensurePersistentConnections: { }
        )

        let historyClient = withDependencies {
            $0.historySyncStateClient = historySyncStateClient
            $0.capabilitySessions = capabilitySessions
            $0.storageClient = .live(storage: storage)
            $0.messages = .live(repo: storage.messages)
        } operation: {
            HistoryClient.live(logger: logger)
        }

        let status = await historyClient.syncConversation(conversationID)
        XCTAssertEqual(status, HistorySyncStatus.success)

        let requests = await transportRecorder.historySyncRequests()
        XCTAssertEqual(requests.count, 1)
        guard let request = requests.first else {
            XCTFail("Missing history sync request")
            return
        }

        XCTAssertTrue(request.messages.isEmpty)
        continuation.finish()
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

        let connectedState = SessionState(
            capability: .llm,
            provider: provider,
            phase: .connected,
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
            withSttSession: { _ in },
            withTtsSession: { _ in },
            withHistorySession: { body in
                if let session = await historySessionHolder.get() {
                    await body(session)
                }
            },
            historySessionSnapshot: {
                await historySessionHolder.get()
            },
            updateInventory: { _, _ in },
            refreshInventory: { _ in },
            ensurePersistentConnections: { }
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
        XCTAssertEqual(status, HistorySyncStatus.skipped)

        let pipelineState = await historyClient.state(conversationID)
        XCTAssertEqual(pipelineState.phase, HistoryConversationPipelineState.Phase.waitingForSession)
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
    private var historyRequests: [HistorySyncRequestEvent] = []

    func record(_ command: TransportCommand) {
        guard case let .realtime(envelope) = command.payload else { return }
        if let request = envelope.decode(HistorySyncRequestEvent.self) {
            historyRequests.append(request)
        } else if let items = envelope.decode(ConversationItemsCreateEvent.self) {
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

    func historySyncRequests() -> [HistorySyncRequestEvent] {
        historyRequests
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
