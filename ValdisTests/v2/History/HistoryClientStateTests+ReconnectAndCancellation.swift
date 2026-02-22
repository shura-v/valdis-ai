import Dependencies
import Logging
import XCTest
@testable import Valdis

extension HistoryClientStateTests {
    func testSyncIncludesEditedHeadAndSoftDeletedTailAfterStaleCursor() async throws {
        let conversationID = UUID()
        let base = Date(timeIntervalSince1970: 1_700_000_000)

        try await storage.conversations.create(
            id: conversationID,
            title: nil,
            createdAt: base,
            state: .idle
        )

        let firstMessageID = UUID()
        let secondMessageID = UUID()
        let thirdMessageID = UUID()
        let fourthMessageID = UUID()

        let firstMessage = MessageSnapshot(
            id: firstMessageID,
            conversationId: conversationID,
            seq: 1,
            isDeleted: false,
            role: .user,
            text: "First",
            createdAt: base.addingTimeInterval(1),
            updatedAt: base.addingTimeInterval(1)
        )
        let secondMessage = MessageSnapshot(
            id: secondMessageID,
            conversationId: conversationID,
            seq: 2,
            isDeleted: false,
            role: .assistant,
            text: "Second",
            createdAt: base.addingTimeInterval(2),
            updatedAt: base.addingTimeInterval(2)
        )
        let thirdMessage = MessageSnapshot(
            id: thirdMessageID,
            conversationId: conversationID,
            seq: 3,
            isDeleted: false,
            role: .user,
            text: "Third",
            createdAt: base.addingTimeInterval(3),
            updatedAt: base.addingTimeInterval(3)
        )
        let fourthMessage = MessageSnapshot(
            id: fourthMessageID,
            conversationId: conversationID,
            seq: 4,
            isDeleted: false,
            role: .assistant,
            text: "Fourth",
            createdAt: base.addingTimeInterval(4),
            updatedAt: base.addingTimeInterval(4)
        )

        try await storage.messages.upsert(firstMessage)
        try await storage.messages.upsert(secondMessage)
        try await storage.messages.upsert(thirdMessage)
        try await storage.messages.upsert(fourthMessage)

        try await historySyncStateClient.saveCursor(
            HistorySyncCursor(
                lastUpdatedAt: secondMessage.updatedAt,
                lastMessageID: secondMessage.id
            ),
            for: conversationID
        )

        _ = try await storage.messages.updateText(
            firstMessageID,
            text: "First edited",
            updatedAt: base.addingTimeInterval(5)
        )
        _ = try await storage.messages.markDeletedAfter(
            reference: secondMessage,
            updatedAt: base.addingTimeInterval(6)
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

        let sentByID = Dictionary(
            uniqueKeysWithValues: request.messages.map { ($0.id, $0) }
        )
        XCTAssertEqual(Set(sentByID.keys), Set([firstMessageID, thirdMessageID, fourthMessageID]))
        XCTAssertEqual(sentByID[firstMessageID]?.text, "First edited")
        XCTAssertEqual(sentByID[firstMessageID]?.isDeleted, false)
        XCTAssertEqual(sentByID[thirdMessageID]?.isDeleted, true)
        XCTAssertEqual(sentByID[fourthMessageID]?.isDeleted, true)

        continuation.finish()
    }

    func testReconnectResendsAllMessagesAfterLastSyncCursor() async throws {
        let conversationID = UUID()
        let base = Date(timeIntervalSince1970: 1_700_000_500)

        try await storage.conversations.create(
            id: conversationID,
            title: nil,
            createdAt: base,
            state: .idle
        )

        let firstMessage = MessageSnapshot(
            id: UUID(),
            conversationId: conversationID,
            seq: 1,
            isDeleted: false,
            role: .user,
            text: "First",
            createdAt: base.addingTimeInterval(1),
            updatedAt: base.addingTimeInterval(1)
        )
        let secondMessage = MessageSnapshot(
            id: UUID(),
            conversationId: conversationID,
            seq: 2,
            isDeleted: false,
            role: .assistant,
            text: "Second",
            createdAt: base.addingTimeInterval(2),
            updatedAt: base.addingTimeInterval(2)
        )
        let thirdMessage = MessageSnapshot(
            id: UUID(),
            conversationId: conversationID,
            seq: 3,
            isDeleted: false,
            role: .user,
            text: "Third",
            createdAt: base.addingTimeInterval(3),
            updatedAt: base.addingTimeInterval(3)
        )

        try await storage.messages.upsert(firstMessage)
        try await storage.messages.upsert(secondMessage)
        try await storage.messages.upsert(thirdMessage)

        try await historySyncStateClient.saveCursor(
            HistorySyncCursor(
                lastUpdatedAt: firstMessage.updatedAt,
                lastMessageID: firstMessage.id
            ),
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
        let disconnectingState = SessionState(
            capability: .llm,
            provider: provider,
            phase: .disconnecting,
            failure: SessionFailure(
                reason: .networkLost,
                message: nil,
                occurredAt: base.addingTimeInterval(10)
            )
        )

        await sessionHolder.set(connectedState)
        continuation.yield(connectedState)
        await sessionHolder.set(disconnectingState)
        continuation.yield(disconnectingState)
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

        let sentIDs = Set(request.messages.map(\.id))
        XCTAssertEqual(sentIDs, Set([secondMessage.id, thirdMessage.id]))
        XCTAssertFalse(sentIDs.contains(firstMessage.id))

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
