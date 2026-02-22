import Dependencies
import Logging
import XCTest
@testable import Valdis

extension HistoryClientStateTests {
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

}
