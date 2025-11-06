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
            withLlmSession: { _, _ in },
            withLlmLease: { _, _ in },
            withSttSession: { _, _ in },
            withTtsSession: { _, _ in },
            withHistorySession: { _, _ in },
            addBeforeDisconnectHook: { _, _ in nil },
            removeBeforeDisconnectHook: { _ in },
            updateSelection: { _ in },
            reset: { _ in }
        )

        let makeHistoryClient: () -> HistoryClient = {
            withDependencies {
                $0.historySyncStateClient = self.historySyncStateClient
                $0.capabilitySessions = stubSessions
                $0.messages = .testValue
                $0.chatRealtime = .testValue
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
            capability: .history,
            kind: .serverBacked,
            label: "History",
            baseURL: "https://example.com"
        )

        let connectionID = UUID()
        let sessionHolder = SessionStateHolder()
        let stream = AsyncStream<SessionState>.makeStream()
        let continuation = stream.continuation

        let capabilitySessions = CapabilitySessionsClient(
            current: { capability in
                guard capability == .history else { return nil }
                return await sessionHolder.get()
            },
            observeStream: { capability, _ in
                guard capability == .history else {
                    return AsyncStream { continuation in continuation.finish() }
                }
                return stream.stream
            },
            withLlmSession: { _, _ in },
            withLlmLease: { _, _ in },
            withSttSession: { _, _ in },
            withTtsSession: { _, _ in },
            withHistorySession: { _, _ in },
            addBeforeDisconnectHook: { _, _ in nil },
            removeBeforeDisconnectHook: { _ in },
            updateSelection: { _ in },
            reset: { _ in }
        )

        let realtimeRecorder = await MainActor.run { ChatRealtimeRecorder() }
        await realtimeRecorder.setConnectionState(.connected)

        let chatRealtime = ChatRealtimeClient(
            connectionState: {
                realtimeRecorder.connectionState
            },
            connect: { _ in },
            disconnect: {},
            send: { event in
                realtimeRecorder.record(event)
            },
            events: {
                AsyncStream { continuation in
                    continuation.finish()
                }
            },
            opened: {
                AsyncStream { continuation in
                    continuation.finish()
                }
            },
            closed: {
                AsyncStream { continuation in
                    continuation.finish()
                }
            },
            waitUntilConnected: { _ in true },
            emitWithAck: { request, _, _, _ in request }
        )

        let historyClient = withDependencies {
            $0.historySyncStateClient = historySyncStateClient
            $0.capabilitySessions = capabilitySessions
            $0.storageClient = .live(storage: storage)
            $0.messages = .live(repo: storage.messages)
            $0.chatRealtime = chatRealtime
        } operation: {
            HistoryClient.live(logger: logger)
        }

        _ = await historyClient.state(conversationID)

        let connectedState = SessionState(
            capability: .history,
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
            capability: .history,
            connectionId: connectionID,
            provider: provider,
            phase: .disconnecting,
            lastTransitionAt: now.addingTimeInterval(1),
            failure: SessionFailure(reason: .networkLost, message: nil, occurredAt: now.addingTimeInterval(1))
        )

        await realtimeRecorder.setConnectionState(.disconnected)
        await sessionHolder.set(disconnectingState)
        continuation.yield(disconnectingState)
        try await Task.sleep(nanoseconds: 50_000_000)

        let reconnectedState = SessionState(
            capability: .history,
            connectionId: connectionID,
            provider: provider,
            phase: .connected,
            lastTransitionAt: now.addingTimeInterval(2),
            failure: nil
        )

        await realtimeRecorder.setConnectionState(.connected)
        await sessionHolder.set(reconnectedState)
        continuation.yield(reconnectedState)
        try await Task.sleep(nanoseconds: 100_000_000)

        continuation.finish()

        _ = historyClient // keep strong reference during async work

        let replayEvents = await MainActor.run { realtimeRecorder.itemEvents }
        XCTAssertTrue(replayEvents.isEmpty)

        let responseEvents = await MainActor.run { realtimeRecorder.responseEvents }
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
            capability: .history,
            kind: .serverBacked,
            label: "History",
            baseURL: "https://example.com"
        )

        let connectionID = UUID()
        let sessionHolder = SessionStateHolder()
        let stream = AsyncStream<SessionState>.makeStream()
        let continuation = stream.continuation

        let capabilitySessions = CapabilitySessionsClient(
            current: { capability in
                guard capability == .history else { return nil }
                return await sessionHolder.get()
            },
            observeStream: { capability, _ in
                guard capability == .history else {
                    return AsyncStream { continuation in continuation.finish() }
                }
                return stream.stream
            },
            withLlmSession: { _, _ in },
            withLlmLease: { _, _ in },
            withSttSession: { _, _ in },
            withTtsSession: { _, _ in },
            withHistorySession: { _, _ in },
            addBeforeDisconnectHook: { _, _ in nil },
            removeBeforeDisconnectHook: { _ in },
            updateSelection: { _ in },
            reset: { _ in }
        )

        let realtimeRecorder = await MainActor.run { ChatRealtimeRecorder() }
        await realtimeRecorder.setConnectionState(.connected)

        let chatRealtime = ChatRealtimeClient(
            connectionState: {
                realtimeRecorder.connectionState
            },
            connect: { _ in },
            disconnect: {},
            send: { event in
                realtimeRecorder.record(event)
            },
            events: {
                AsyncStream { continuation in
                    continuation.finish()
                }
            },
            opened: {
                AsyncStream { continuation in
                    continuation.finish()
                }
            },
            closed: {
                AsyncStream { continuation in
                    continuation.finish()
                }
            },
            waitUntilConnected: { _ in true },
            emitWithAck: { request, _, _, _ in request }
        )

        let historyClient = withDependencies {
            $0.historySyncStateClient = historySyncStateClient
            $0.capabilitySessions = capabilitySessions
            $0.storageClient = .live(storage: storage)
            $0.messages = .live(repo: storage.messages)
            $0.chatRealtime = chatRealtime
        } operation: {
            HistoryClient.live(logger: logger)
        }

        _ = await historyClient.state(conversationID)

        let connectedState = SessionState(
            capability: .history,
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
            capability: .history,
            connectionId: connectionID,
            provider: provider,
            phase: .disconnecting,
            lastTransitionAt: now.addingTimeInterval(1),
            failure: SessionFailure(reason: .networkLost, message: nil, occurredAt: now.addingTimeInterval(1))
        )

        await realtimeRecorder.setConnectionState(.disconnected)
        await sessionHolder.set(disconnectingState)
        continuation.yield(disconnectingState)
        try await Task.sleep(nanoseconds: 50_000_000)

        let reconnectedState = SessionState(
            capability: .history,
            connectionId: connectionID,
            provider: provider,
            phase: .connected,
            lastTransitionAt: now.addingTimeInterval(2),
            failure: nil
        )

        await realtimeRecorder.setConnectionState(.connected)
        await sessionHolder.set(reconnectedState)
        continuation.yield(reconnectedState)
        try await Task.sleep(nanoseconds: 100_000_000)

        continuation.finish()

        _ = historyClient // keep strong reference during async work

        let replayEvents = await MainActor.run { realtimeRecorder.itemEvents }
        XCTAssertFalse(replayEvents.isEmpty)
        let replay = try XCTUnwrap(replayEvents.last)
        XCTAssertEqual(replay.conversation_id, conversationID)
        XCTAssertEqual(replay.items.count, 1)
        XCTAssertEqual(replay.items.first?.id, userMessage.id)
        XCTAssertEqual(replay.items.first?.text, userMessage.text)

        let responseEvents = await MainActor.run { realtimeRecorder.responseEvents }
        XCTAssertTrue(responseEvents.isEmpty)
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

@MainActor
private final class ChatRealtimeRecorder {
    private(set) var itemEvents: [ConversationItemsCreateEvent] = []
    private(set) var responseEvents: [ConversationResponseCreateEvent] = []
    var connectionState: RealtimeAgentConnectionState = .disconnected

    func record(_ event: any RealtimeEvent) {
        if let items = event as? ConversationItemsCreateEvent {
            itemEvents.append(items)
        } else if let response = event as? ConversationResponseCreateEvent {
            responseEvents.append(response)
        }
    }

    func setConnectionState(_ state: RealtimeAgentConnectionState) {
        connectionState = state
    }
}
