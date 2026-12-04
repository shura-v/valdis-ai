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

    func testHistorySyncTimesOutWithoutHangingWhenResponseNeverArrives() async throws {
        let conversationID = UUID()
        let sessionHolder = SessionStateHolder()
        let historySessionHolder = HistorySessionHolder()
        let stream = AsyncStream<SessionState>.makeStream()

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
        stream.continuation.yield(connectedState)

        let policy = SessionPolicy(requestTimeout: .milliseconds(80))
        let baseTransport = HangingHistoryTransportConnection(policy: policy)
        let transport = BroadcastingTransportConnection(base: baseTransport)
        await historySessionHolder.set(HistorySession(mode: .sharedWithLlm, transport: transport))

        let capabilitySessions = CapabilitySessionsClient(
            current: { capability in
                guard capability == .llm else { return nil }
                return await sessionHolder.get()
            },
            observeStream: { capability, _ in
                guard capability == .llm else {
                    return AsyncStream { $0.finish() }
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
            $0.sessionPolicy = policy
        } operation: {
            HistoryClient.live(logger: logger)
        }

        let status = await historyClient.syncConversation(conversationID)
        XCTAssertEqual(status, .failed(HistorySyncError(message: "Connection unavailable")))
        await transport.shutdown()
    }

    func testHistorySyncReceivesImmediateResponseOverBroadcastingTransport() async throws {
        let conversationID = UUID()
        let sessionHolder = SessionStateHolder()
        let historySessionHolder = HistorySessionHolder()
        let stream = AsyncStream<SessionState>.makeStream()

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
        stream.continuation.yield(connectedState)

        let policy = SessionPolicy(requestTimeout: .seconds(2))
        let recorder = HistoryTransportRecorder()
        let baseTransport = NoisyImmediateHistoryTransportConnection(policy: policy, recorder: recorder)
        let transport = BroadcastingTransportConnection(base: baseTransport)
        await historySessionHolder.set(HistorySession(mode: .sharedWithLlm, transport: transport))

        let capabilitySessions = CapabilitySessionsClient(
            current: { capability in
                guard capability == .llm else { return nil }
                return await sessionHolder.get()
            },
            observeStream: { capability, _ in
                guard capability == .llm else {
                    return AsyncStream { $0.finish() }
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
            $0.sessionPolicy = policy
        } operation: {
            HistoryClient.live(logger: logger)
        }

        let status = await historyClient.syncConversation(conversationID)
        XCTAssertEqual(status, .success)
        await transport.shutdown()
    }
}

private actor HangingHistoryTransportConnection: TransportConnection {
    nonisolated let policy: SessionPolicy
    private let eventStream: AsyncStream<RealtimeSessionEvent>
    private let eventContinuation: AsyncStream<RealtimeSessionEvent>.Continuation

    init(policy: SessionPolicy) {
        self.policy = policy
        let pair = AsyncStream<RealtimeSessionEvent>.makeStream()
        self.eventStream = pair.stream
        self.eventContinuation = pair.continuation
    }

    func send(_ command: TransportCommand) async throws {
        guard case let .realtime(envelope) = command.payload else { return }
        // Reply to preflight so we specifically exercise historySyncRequest timeout.
        if envelope.type == .attachmentSyncPreflightRequest,
           let request = envelope.decode(AttachmentSyncPreflightRequestEvent.self) {
            let response = AttachmentSyncPreflightResponseEvent(
                request_id: request.request_id,
                conversation_id: request.conversation_id,
                upload_attachment_ids: [],
                download_attachment_ids: []
            )
            let responseEnvelope = try RealtimeEventEnvelope(response)
            eventContinuation.yield(.message(responseEnvelope))
        }
    }

    nonisolated func events() -> AsyncStream<RealtimeSessionEvent> {
        eventStream
    }

    nonisolated func provisioningEvents() -> AsyncStream<ProvisionEvent> {
        AsyncStream { $0.finish() }
    }

    nonisolated func cancel(id _: TransportCancellation) {}

    func shutdown() async {
        eventContinuation.finish()
    }
}

private actor NoisyImmediateHistoryTransportConnection: TransportConnection {
    nonisolated let policy: SessionPolicy
    private let recorder: HistoryTransportRecorder
    private let eventStream: AsyncStream<RealtimeSessionEvent>
    private let eventContinuation: AsyncStream<RealtimeSessionEvent>.Continuation

    init(policy: SessionPolicy, recorder: HistoryTransportRecorder) {
        self.policy = policy
        self.recorder = recorder
        let pair = AsyncStream<RealtimeSessionEvent>.makeStream()
        self.eventStream = pair.stream
        self.eventContinuation = pair.continuation
    }

    func send(_ command: TransportCommand) async throws {
        await recorder.record(command)
        guard case let .realtime(envelope) = command.payload else { return }

        if envelope.type == .attachmentSyncPreflightRequest,
           let request = envelope.decode(AttachmentSyncPreflightRequestEvent.self) {
            let response = AttachmentSyncPreflightResponseEvent(
                request_id: request.request_id,
                conversation_id: request.conversation_id,
                upload_attachment_ids: [],
                download_attachment_ids: []
            )
            eventContinuation.yield(.message(try RealtimeEventEnvelope(response)))
            // Immediately overwrite broadcaster's replayLatest slot with unrelated noise.
            eventContinuation.yield(.connected)
            return
        }

        if envelope.type == .historySyncRequest,
           let request = envelope.decode(HistorySyncRequestEvent.self) {
            let response = HistorySyncResponseEvent(
                request_id: request.request_id,
                conversation_id: request.conversation_id,
                cursor: request.cursor,
                messages: []
            )
            eventContinuation.yield(.message(try RealtimeEventEnvelope(response)))
            eventContinuation.yield(.connected)
        }
    }

    nonisolated func events() -> AsyncStream<RealtimeSessionEvent> {
        eventStream
    }

    nonisolated func provisioningEvents() -> AsyncStream<ProvisionEvent> {
        AsyncStream { $0.finish() }
    }

    nonisolated func cancel(id _: TransportCancellation) {}

    func shutdown() async {
        eventContinuation.finish()
    }
}
