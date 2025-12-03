import Dependencies
import Foundation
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
            baseURL: "wss://example.com",
            params: .default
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

    func testHistorySyncRequestSplitsIntoByteSizedChunks() async throws {
        let conversationID = UUID()
        let now = Date()

        try await storage.conversations.create(
            id: conversationID,
            title: "Chunky",
            createdAt: now,
            state: .idle
        )

        let text = String(repeating: "payload", count: 512)
        for index in 0..<3 {
            let snapshot = MessageSnapshot(
                id: UUID(),
                conversationId: conversationID,
                seq: index,
                role: .user,
                text: "\(text)-\(index)",
                createdAt: now.addingTimeInterval(TimeInterval(index)),
                updatedAt: now.addingTimeInterval(TimeInterval(index))
            )
            try await storage.messages.upsert(snapshot)
        }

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
            reset: { _ in },
            updateInventory: { _, _ in },
            refreshInventory: { _ in }
        )

        guard
            let conversationSnapshot = try await storage.conversations.snapshot(conversationID)
        else {
            XCTFail("Missing conversation snapshot")
            return
        }
        let durableMessages = try await storage.messages.orderedMessages(conversationId: conversationID)
        XCTAssertGreaterThanOrEqual(durableMessages.count, 2)

        func encodedSize(
            _ messages: [MessageSnapshot],
            includeConversation: Bool
        ) throws -> Int {
            let request = HistorySyncRequestEvent(
                request_id: UUID(),
                conversation_id: conversationID,
                cursor: HistorySyncCursor(),
                messages: messages,
                conversation: includeConversation ? conversationSnapshot : nil
            )
            let envelope = try RealtimeEventEnvelope(request)
            let payloadObject = try JSONSerialization.jsonObject(with: envelope.payload)
            let wrapped: [String: Any] = [
                "type": envelope.type.rawValue,
                "payload": payloadObject
            ]
            let data = try JSONSerialization.data(withJSONObject: wrapped)
            return data.count
        }

        let firstTwo = Array(durableMessages.prefix(2))
        let singleWithConversation = try encodedSize([firstTwo[0]], includeConversation: true)
        let doubleWithConversation = try encodedSize(firstTwo, includeConversation: true)
        let singleWithoutConversation = try encodedSize([firstTwo[0]], includeConversation: false)
        let doubleWithoutConversation = try encodedSize(firstTwo, includeConversation: false)

        let lowerBound = max(singleWithConversation, singleWithoutConversation)
        let upperBound = min(doubleWithConversation, doubleWithoutConversation) - 1
        XCTAssertGreaterThan(
            upperBound,
            lowerBound,
            "Fixture must allow at least one message per chunk"
        )

        let payloadLimit = lowerBound + (upperBound - lowerBound) / 2

        let payloadProvider = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .serverBacked,
            label: "History",
            baseURL: "wss://example.com",
            params: ProviderInstanceParams(realtimePayloadLimitBytes: payloadLimit)
        )

        let payloadConnectedState = SessionState(
            capability: .llm,
            provider: payloadProvider,
            phase: .connected,
            failure: nil
        )

        await sessionHolder.set(payloadConnectedState)
        continuation.yield(payloadConnectedState)

        let historyClient = withDependencies {
            $0.historySyncStateClient = historySyncStateClient
            $0.capabilitySessions = capabilitySessions
            $0.storageClient = .live(storage: storage)
            $0.messages = .live(repo: storage.messages)
            $0.sessionPolicy = SessionPolicy()
        } operation: {
            HistoryClient.live(logger: logger)
        }

        await historySessionHolder.set(HistorySession(mode: .sharedWithLlm, transport: transport))

        let status: HistorySyncStatus = await historyClient.syncConversation(conversationID)
        XCTAssertEqual(status, .success)
        continuation.finish()

        let requests = await transportRecorder.historyRequests()
        XCTAssertGreaterThan(requests.count, 1)
        XCTAssertEqual(requests.filter { $0.conversation != nil }.count, 1)
        XCTAssertTrue(requests.dropFirst().allSatisfy { $0.conversation == nil })
        XCTAssertTrue(requests.allSatisfy { $0.payload_limit_bytes == payloadLimit })

        let totalMessages = requests.reduce(into: 0) { partialResult, request in
            partialResult += request.messages.count
        }
        XCTAssertEqual(totalMessages, durableMessages.count)
    }

    func testHistorySyncRequestsAdditionalChunksWhenServerStreamsResponses() async throws {
        let conversationID = UUID()
        let now = Date()

        try await storage.conversations.create(
            id: conversationID,
            title: "Remote heavy",
            createdAt: now,
            state: .idle
        )

        let remoteMessageOne = MessageSnapshot(
            id: UUID(),
            conversationId: conversationID,
            seq: 1,
            role: .assistant,
            text: "First remote chunk",
            createdAt: now.addingTimeInterval(10),
            updatedAt: now.addingTimeInterval(10)
        )
        let remoteMessageTwo = MessageSnapshot(
            id: UUID(),
            conversationId: conversationID,
            seq: 2,
            role: .assistant,
            text: "Second remote chunk",
            createdAt: now.addingTimeInterval(20),
            updatedAt: now.addingTimeInterval(20)
        )

        let sessionHolder = SessionStateHolder()
        let historySessionHolder = HistorySessionHolder()
        let stream = AsyncStream<SessionState>.makeStream()
        let continuation = stream.continuation

        let transportRecorder = HistoryTransportRecorder()
        let chunkedTransport = ChunkedHistorySyncTransportConnection(
            recorder: transportRecorder,
            responseChunks: [
                [remoteMessageOne],
                [remoteMessageTwo],
                []
            ]
        )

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

        await historySessionHolder.set(HistorySession(mode: .sharedWithLlm, transport: chunkedTransport))

        let status: HistorySyncStatus = await historyClient.syncConversation(conversationID)
        XCTAssertEqual(status, .success)
        continuation.finish()

        let storedMessages = try await storage.messages.orderedMessages(conversationId: conversationID)
        XCTAssertEqual(storedMessages.count, 2)
        XCTAssertTrue(storedMessages.contains(where: { $0.id == remoteMessageOne.id }))
        XCTAssertTrue(storedMessages.contains(where: { $0.id == remoteMessageTwo.id }))

        let requests = await transportRecorder.historyRequests()
        XCTAssertEqual(requests.count, 3)
        XCTAssertEqual(requests.filter { $0.conversation != nil }.count, 1)
        XCTAssertTrue(requests.dropFirst().allSatisfy { $0.conversation == nil })
        XCTAssertTrue(
            requests.allSatisfy { $0.payload_limit_bytes == SessionPolicy.defaultRealtimePayloadLimitBytes }
        )
    }

    func testConversationBlocksAfterDisconnectUntilReconnect() async throws {
        let conversationID = UUID()
        let now = Date()

        try await storage.conversations.create(
            id: conversationID,
            title: "Blocking",
            createdAt: now,
            state: .idle
        )

        let sessionHolder = SessionStateHolder()
        let historySessionHolder = HistorySessionHolder()
        let stream = AsyncStream<SessionState>.makeStream()
        let continuation = stream.continuation

        let disconnectRecorder = HistoryTransportRecorder()
        let disconnectingTransport = DisconnectingHistoryTransportConnection(recorder: disconnectRecorder)
        await historySessionHolder.set(HistorySession(mode: .sharedWithLlm, transport: disconnectingTransport))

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

        let firstStatus = await historyClient.syncConversation(conversationID)
        XCTAssertEqual(firstStatus, .failed(HistorySyncError(message: "Connection unavailable")))
        let blockedState = await historyClient.state(conversationID)
        XCTAssertEqual(blockedState.phase, .blocked)

        let secondStatus = await historyClient.syncConversation(conversationID)
        XCTAssertEqual(secondStatus, .skipped)
        let requests = await disconnectRecorder.historyRequests()
        XCTAssertEqual(requests.count, 1)

        let healthyRecorder = HistoryTransportRecorder()
        let healthyTransport = HistorySyncTransportConnection(recorder: healthyRecorder)
        await historySessionHolder.set(HistorySession(mode: .sharedWithLlm, transport: healthyTransport))
        continuation.yield(connectedState)
        try await Task.sleep(nanoseconds: 50_000_000)

        let thirdStatus = await historyClient.syncConversation(conversationID)
        XCTAssertEqual(thirdStatus, .success)
        let finalState = await historyClient.state(conversationID)
        XCTAssertEqual(finalState.phase, .idle)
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
    private var historySyncRequests: [HistorySyncRequestEvent] = []

    func record(_ command: TransportCommand) {
        guard case let .realtime(envelope) = command.payload else { return }
        if let request = envelope.decode(HistorySyncRequestEvent.self) {
            historySyncRequests.append(request)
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

    func historyRequests() -> [HistorySyncRequestEvent] {
        historySyncRequests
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

    deinit {
        eventContinuation.finish()
    }
}

actor ChunkedHistorySyncTransportConnection: TransportConnection {
    nonisolated let policy: SessionPolicy
    private let recorder: HistoryTransportRecorder
    private let eventStream: AsyncStream<RealtimeSessionEvent>
    private let eventContinuation: AsyncStream<RealtimeSessionEvent>.Continuation
    private var responseChunks: [[MessageSnapshot]]

    init(
        policy: SessionPolicy = SessionPolicy(),
        recorder: HistoryTransportRecorder,
        responseChunks: [[MessageSnapshot]]
    ) {
        self.policy = policy
        self.recorder = recorder
        let stream = AsyncStream<RealtimeSessionEvent>.makeStream()
        self.eventStream = stream.stream
        self.eventContinuation = stream.continuation
        self.responseChunks = responseChunks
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

        let chunk = responseChunks.isEmpty ? [] : responseChunks.removeFirst()
        let nextCursor: HistorySyncCursor
        if let last = chunk.last {
            nextCursor = HistorySyncCursor(
                lastUpdatedAt: last.updatedAt,
                lastMessageID: last.id
            )
        } else {
            nextCursor = request.cursor
        }

        let response = HistorySyncResponseEvent(
            request_id: request.request_id,
            conversation_id: request.conversation_id,
            cursor: nextCursor,
            messages: chunk
        )
        let responseEnvelope = try RealtimeEventEnvelope(response)
        eventContinuation.yield(.message(responseEnvelope))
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

    deinit {
        eventContinuation.finish()
    }
}

actor DisconnectingHistoryTransportConnection: TransportConnection {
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
        eventContinuation.yield(.disconnected(RealtimeSessionDisconnection(reason: "test_disconnect", willRetry: false)))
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
