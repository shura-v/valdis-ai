import ComposableArchitecture
import Foundation
import XCTest

@testable import Valdis

@MainActor
final class ChatConversationFeatureTests: XCTestCase {
    func testConversationCreationAndFlush() async throws {
        actor EventSink {
            private(set) var createdConversationIds: [UUID] = []
            private(set) var upsertedMessages: [MessageSnapshot] = []
            private(set) var realtimeEvents: [any RealtimeEvent] = []
            private(set) var workflowEvents: [ProviderResponseCreateEvent] = []
            private(set) var persistedActiveIds: [UUID?] = []

            func appendCreatedConversationId(_ id: UUID) { createdConversationIds.append(id) }
            func appendUpsertedMessage(_ snapshot: MessageSnapshot) { upsertedMessages.append(snapshot) }
            func appendRealtimeEvent(_ event: any RealtimeEvent) { realtimeEvents.append(event) }
            func appendWorkflowEvent(_ event: ProviderResponseCreateEvent) { workflowEvents.append(event) }
            func appendPersistedActiveId(_ id: UUID?) { persistedActiveIds.append(id) }
        }

        let conversationId = UUID(uuidString: "10000000-0000-0000-0000-000000000000")!
        let messageId = UUID(uuidString: "20000000-0000-0000-0000-000000000000")!
        let uuidList1: [UUID] = [conversationId, messageId]

        final class UUIDFeeder {
            private var list: [UUID]
            private var index: Int = 0
            init(_ list: [UUID]) { self.list = list }
            func next() -> UUID {
                defer { index += 1 }
                return list[index]
            }
        }
        let uuidFeeder1 = UUIDFeeder(uuidList1)

        let connectionState: RealtimeAgentConnectionState = .disconnected

        let sink = EventSink()

        let store = TestStore(initialState: ChatConversationFeature.State()) {
            ChatConversationFeature()
        }
        store.dependencies.uuid = .init { uuidFeeder1.next() }
        store.dependencies.date = .init { Date(timeIntervalSince1970: 1_000) }
        store.dependencies.chatRealtime.connectionState = { connectionState }
        store.dependencies.chatRealtime.send = { event in
            Task { await sink.appendRealtimeEvent(event) }
        }
        store.dependencies.conversations.createWithId = { id, _, createdAt, state in
            Task { await sink.appendCreatedConversationId(id) }
            XCTAssertEqual(createdAt, Date(timeIntervalSince1970: 1_000))
            XCTAssertEqual(state, .sending)
        }
        store.dependencies.messages.upsert = { snapshot in
            Task { await sink.appendUpsertedMessage(snapshot) }
        }
        store.dependencies.messages.highestAcknowledgedSequence = { _, _ in 0 }
        store.dependencies.chatWorkflow.requiresConnection = { false }
        store.dependencies.chatWorkflow.submit = { event in
            Task { await sink.appendWorkflowEvent(event) }
        }
        store.dependencies.chatSelection.llmSelection = {
            RoleSelectionSnapshot(
                instanceId: UUID(uuidString: "30000000-0000-0000-0000-000000000000")!,
                resourceID: "test-model",
                params: nil,
                updatedAt: Date()
            )
        }
        store.dependencies.chatSettings.setActiveConversationId = { id in
            Task { await sink.appendPersistedActiveId(id) }
        }

        await store.send(.sendText("Hello")) {
            $0.activeConversationId = conversationId
            $0.awaitingConversationCreation = [conversationId]
            $0.nextBufferedOrder = 1
            $0.bufferedMessages[messageId] = .init(
                id: messageId,
                conversationId: conversationId,
                payload: .init(text: "Hello", id: messageId),
                order: 1,
                createdAt: Date(timeIntervalSince1970: 1_000)
            )
        }

        await Task.yield()

        let createdIds = await sink.createdConversationIds
        XCTAssertEqual(createdIds, [conversationId])
        let upserts = await sink.upsertedMessages
        XCTAssertEqual(upserts.count, 1)
        let persistedIds = await sink.persistedActiveIds
        XCTAssertEqual(persistedIds, [conversationId])

        let createdEvent = ConversationCreatedEvent(
            conversation_id: conversationId,
            conversation: nil
        )

        let createdEnvelope = try RealtimeEventEnvelope(createdEvent)

        await store.send(.realtimeEvent(createdEnvelope)) {
            $0.awaitingConversationCreation = []
            $0.mode = .idle
        }

        await store.receive(.delegate(.conversationEvent(.created(nil))))
        await store.receive(.requestHistory(shouldFlush: false))
        await store.receive(.flushBufferedMessages)

        await Task.yield()

        let sentRealtime = await sink.realtimeEvents
        XCTAssertEqual(sentRealtime.compactMap { $0 as? ConversationCreateEvent }.count, 1)
        XCTAssertEqual(sentRealtime.compactMap { $0 as? ConversationSubscribeEvent }.count, 1)

        let wfEvents = await sink.workflowEvents
        XCTAssertEqual(wfEvents.count, 1)
        XCTAssertEqual(wfEvents.first?.conversation_id, conversationId)
        XCTAssertEqual(wfEvents.first?.messages.first?.text, "Hello")
    }

    @MainActor
    func testHistorySequenceResponseSkipsDuplicateRequest() async throws {
        let conversationId = UUID(uuidString: "40000000-0000-0000-0000-000000000000")!
        let pendingId = UUID(uuidString: "50000000-0000-0000-0000-000000000000")!

        actor SentEvents {
            private(set) var events: [any RealtimeEvent] = []
            func append(_ e: any RealtimeEvent) { events.append(e) }
        }
        let sent = SentEvents()

        let store = TestStore(
            initialState: ChatConversationFeature.State(
                mode: .loading,
                activeConversationId: conversationId,
                pendingHistory: .init(id: pendingId, conversationId: conversationId, fromSeq: 10)
            )
        ) {
            ChatConversationFeature()
        }
        await MainActor.run {
            store.dependencies.chatRealtime.send = { event in
                Task { await sent.append(event) }
            }
        }

        await store.send(.historySequenceResponse(conversationId: conversationId, sequence: 10))

        await Task.yield()

        let events = await sent.events
        XCTAssertEqual(
            events.compactMap { $0 as? ConversationSubscribeEvent }.count,
            1
        )
        XCTAssertEqual(store.state.pendingHistory?.id, pendingId)
    }

    @MainActor
    func testHistorySequenceResponseRequestsNewHistory() async {
        let conversationId = UUID(uuidString: "60000000-0000-0000-0000-000000000000")!
        let historyRequestId = UUID(uuidString: "70000000-0000-0000-0000-000000000000")!
        let uuidList2: [UUID] = [historyRequestId]
        final class UUIDFeeder2 {
            private var list: [UUID]
            private var index: Int = 0
            init(_ list: [UUID]) { self.list = list }
            func next() -> UUID {
                defer { index += 1 }
                return list[index]
            }
        }
        let uuidFeeder2 = UUIDFeeder2(uuidList2)

        actor SentEvents {
            private(set) var events: [any RealtimeEvent] = []
            func append(_ e: any RealtimeEvent) { events.append(e) }
        }
        let sent = SentEvents()

        let store = TestStore(
            initialState: ChatConversationFeature.State(
                mode: .idle,
                activeConversationId: conversationId
            )
        ) {
            ChatConversationFeature()
        }

        await MainActor.run {
            store.dependencies.uuid = .init { uuidFeeder2.next() }
            store.dependencies.chatRealtime.send = { event in
                Task { await sent.append(event) }
            }
        }

        await store.send(.historySequenceResponse(conversationId: conversationId, sequence: 3)) {
            $0.pendingHistory = .init(
                id: historyRequestId,
                conversationId: conversationId,
                fromSeq: 3
            )
            $0.mode = .loading
        }

        await Task.yield()

        let events = await sent.events
        XCTAssertEqual(
            events.compactMap { $0 as? ConversationHistoryRequestEvent }.count,
            1
        )
    }

    @MainActor
    func testHistoryErrorFlushesBufferedMessages() async {
        let conversationId = UUID(uuidString: "80000000-0000-0000-0000-000000000000")!
        let requestId = UUID(uuidString: "90000000-0000-0000-0000-000000000000")!

        actor Counter {
            private(set) var value = 0
            func inc() { value += 1 }
        }
        let counter = Counter()

        let store = TestStore(
            initialState: ChatConversationFeature.State(
                mode: .loading,
                activeConversationId: conversationId,
                pendingHistory: .init(id: requestId, conversationId: conversationId, fromSeq: nil),
                bufferedMessages: [
                    UUID(uuidString: "A0000000-0000-0000-0000-000000000000")!: .init(
                        id: UUID(uuidString: "A0000000-0000-0000-0000-000000000000")!,
                        conversationId: conversationId,
                        payload: .init(text: "Hi", id: UUID(uuidString: "A0000000-0000-0000-0000-000000000000")!),
                        order: 1,
                        createdAt: Date()
                    )
                ],
                shouldFlushBufferAfterHistory: true
            )
        ) {
            ChatConversationFeature()
        }

        await MainActor.run {
            store.dependencies.chatRealtime.connectionState = { .connected }
            store.dependencies.chatWorkflow.requiresConnection = { false }
            store.dependencies.chatWorkflow.submit = { _ in Task { await counter.inc() } }
            store.dependencies.chatSelection.llmSelection = { nil }
        }

        let errorEvent = ErrorEvent(
            error: .init(
                message: "History failed",
                details: [
                    "type": RealtimeEventType.conversationHistoryRequest.rawValue,
                    "request_id": requestId.uuidString,
                ]
            )
        )

        let errorEnvelope = try! RealtimeEventEnvelope(errorEvent)

        await store.send(.realtimeEvent(errorEnvelope)) {
            $0.pendingHistory = nil
            $0.mode = .error("History failed.")
            $0.shouldFlushBufferAfterHistory = false
        }

        await store.receive(.flushBufferedMessages)
        await Task.yield()
        let flushes = await counter.value
        XCTAssertEqual(flushes, 1)
    }

    @MainActor
    func testAgentDidCloseResetsState() async {
        let conversationId = UUID(uuidString: "B0000000-0000-0000-0000-000000000000")!

        let store = TestStore(
            initialState: ChatConversationFeature.State(
                mode: .loading,
                activeConversationId: conversationId,
                pendingHistory: .init(id: UUID(), conversationId: conversationId, fromSeq: 2),
                shouldFlushBufferAfterHistory: true,
                hasRequestedPrimarySync: true
            )
        ) {
            ChatConversationFeature()
        }

        await store.send(.agent(.didClose)) {
            $0.mode = .idle
            $0.pendingHistory = nil
            $0.shouldFlushBufferAfterHistory = false
            $0.hasRequestedPrimarySync = false
        }
    }

    @MainActor
    func testRetryActiveInferenceRequiresConnection() async {
        let conversationId = UUID(uuidString: "C0000000-0000-0000-0000-000000000000")!

        actor RetrySink {
            private(set) var submissions: [ProviderResponseCreateEvent] = []
            private(set) var updatedStates: [(UUID, ConversationState)] = []
            func appendSubmission(_ e: ProviderResponseCreateEvent) { submissions.append(e) }
            func appendUpdated(_ pair: (UUID, ConversationState)) { updatedStates.append(pair) }
        }
        let retrySink = RetrySink()

        var connectionState: RealtimeAgentConnectionState = .disconnected

        let store = TestStore(
            initialState: ChatConversationFeature.State(
                mode: .idle,
                activeConversationId: conversationId,
                bufferedMessages: [
                    UUID(uuidString: "C0000000-0000-0000-0000-000000000001")!: .init(
                        id: UUID(uuidString: "C0000000-0000-0000-0000-000000000001")!,
                        conversationId: conversationId,
                        payload: .init(text: "Ping", id: UUID(uuidString: "C0000000-0000-0000-0000-000000000001")!),
                        order: 1,
                        createdAt: Date()
                    )
                ]
            )
        ) {
            ChatConversationFeature()
        }

        await MainActor.run {
            store.dependencies.chatWorkflow.requiresConnection = { true }
            store.dependencies.chatWorkflow.submit = { event in Task { await retrySink.appendSubmission(event) } }
            store.dependencies.chatSelection.llmSelection = { nil }
            store.dependencies.chatRealtime.connectionState = { connectionState }
            store.dependencies.conversations.updateState = { id, state in Task { await retrySink.appendUpdated((id, state)) } }
        }

        await store.send(.retryActiveInference)
        await Task.yield()
        let subs = await retrySink.submissions
        XCTAssertTrue(subs.isEmpty)

        connectionState = .connected
        await store.send(.retryActiveInference)
        await Task.yield()

        let updates = await retrySink.updatedStates
        let subs2 = await retrySink.submissions
        XCTAssertEqual(updates.count, 1)
        XCTAssertEqual(subs2.count, 1)
        XCTAssertEqual(subs2.first?.conversation_id, conversationId)
    }
}

