import ComposableArchitecture
import Foundation
@testable import Valdis
import XCTest

@MainActor
final class ChatConversationFeatureTests: XCTestCase {
    func testConversationCreationAndFlush() async throws {
        let conversationId = UUID(uuidString: "10000000-0000-0000-0000-000000000000")!
        let messageId = UUID(uuidString: "20000000-0000-0000-0000-000000000000")!
        var uuidValues = [conversationId, messageId].makeIterator()
        var createdConversationIds: [UUID] = []
        var upsertedMessages: [MessageSnapshot] = []
        var realtimeEvents: [RealtimeEvent] = []
        var workflowEvents: [ProviderResponseCreateEvent] = []
        var persistedActiveIds: [UUID?] = []
        var connectionState: RealtimeAgentConnectionState = .disconnected

        let store = TestStore(initialState: ChatConversationFeature.State()) {
            ChatConversationFeature()
        }
        store.dependencies.uuid = .init { uuidValues.next()! }
        store.dependencies.date = .init { Date(timeIntervalSince1970: 1_000) }
        store.dependencies.chatRealtime.connectionState = { connectionState }
        store.dependencies.chatRealtime.send = { event in
            realtimeEvents.append(event)
        }
        store.dependencies.conversations.createWithId = { id, _, createdAt, state in
            createdConversationIds.append(id)
            XCTAssertEqual(createdAt, Date(timeIntervalSince1970: 1_000))
            XCTAssertEqual(state, .sending)
        }
        store.dependencies.messages.upsert = { snapshot in
            upsertedMessages.append(snapshot)
        }
        store.dependencies.messages.highestAcknowledgedSequence = { _, _ in 0 }
        store.dependencies.chatWorkflow.requiresConnection = { false }
        store.dependencies.chatWorkflow.submit = { event in
            workflowEvents.append(event)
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
            persistedActiveIds.append(id)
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

        XCTAssertEqual(createdConversationIds, [conversationId])
        XCTAssertEqual(upsertedMessages.count, 1)
        XCTAssertEqual(persistedActiveIds, [conversationId])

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

        XCTAssertEqual(realtimeEvents.compactMap { $0 as? ConversationCreateEvent }.count, 1)
        XCTAssertEqual(
            realtimeEvents.compactMap { $0 as? ConversationSubscribeEvent }.count,
            1
        )
        XCTAssertEqual(workflowEvents.count, 1)
        XCTAssertEqual(workflowEvents.first?.conversation_id, conversationId)
        XCTAssertEqual(workflowEvents.first?.messages.first?.text, "Hello")
    }
}

    func testHistorySequenceResponseSkipsDuplicateRequest() async throws {
        let conversationId = UUID(uuidString: "40000000-0000-0000-0000-000000000000")!
        let pendingId = UUID(uuidString: "50000000-0000-0000-0000-000000000000")!
        var sentEvents: [RealtimeEvent] = []

        let store = TestStore(
            initialState: ChatConversationFeature.State(
                mode: .loading,
                activeConversationId: conversationId,
                pendingHistory: .init(id: pendingId, conversationId: conversationId, fromSeq: 10)
            )
        ) {
            ChatConversationFeature()
        }
        store.dependencies.chatRealtime.send = { event in
            sentEvents.append(event)
        }

        await store.send(.historySequenceResponse(conversationId: conversationId, sequence: 10))

        await Task.yield()

        XCTAssertEqual(
            sentEvents.compactMap { $0 as? ConversationSubscribeEvent }.count,
            1
        )
        XCTAssertEqual(store.state.pendingHistory?.id, pendingId)
    }

    func testHistorySequenceResponseRequestsNewHistory() async {
        let conversationId = UUID(uuidString: "60000000-0000-0000-0000-000000000000")!
        let historyRequestId = UUID(uuidString: "70000000-0000-0000-0000-000000000000")!
        var uuidValues = [historyRequestId].makeIterator()
        var sentEvents: [RealtimeEvent] = []

        let store = TestStore(
            initialState: ChatConversationFeature.State(
                mode: .idle,
                activeConversationId: conversationId
            )
        ) {
            ChatConversationFeature()
        }
        store.dependencies.uuid = .init { uuidValues.next()! }
        store.dependencies.chatRealtime.send = { event in
            sentEvents.append(event)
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

        XCTAssertEqual(
            sentEvents.compactMap { $0 as? ConversationHistoryRequestEvent }.count,
            1
        )
    }

    func testHistoryErrorFlushesBufferedMessages() async {
        let conversationId = UUID(uuidString: "80000000-0000-0000-0000-000000000000")!
        let requestId = UUID(uuidString: "90000000-0000-0000-0000-000000000000")!
        var flushes = 0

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
        store.dependencies.chatRealtime.connectionState = { .connected }
        store.dependencies.chatWorkflow.requiresConnection = { false }
        store.dependencies.chatWorkflow.submit = { _ in flushes += 1 }
        store.dependencies.chatSelection.llmSelection = { nil }

        let errorEvent = ErrorEvent(
            error: .init(
                message: "History failed",
                details: [
                    "type": RealtimeEventType.conversationHistoryRequest.rawValue,
                    "request_id": requestId.uuidString
                ]
            )
        )

        let errorEnvelope = try RealtimeEventEnvelope(errorEvent)

        await store.send(.realtimeEvent(errorEnvelope)) {
            $0.pendingHistory = nil
            $0.mode = .error("History failed.")
            $0.shouldFlushBufferAfterHistory = false
        }

        await store.receive(.flushBufferedMessages)
        await Task.yield()
        XCTAssertEqual(flushes, 1)
    }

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

    func testRetryActiveInferenceRequiresConnection() async {
        let conversationId = UUID(uuidString: "C0000000-0000-0000-0000-000000000000")!
        var connectionState: RealtimeAgentConnectionState = .disconnected
        var submissions: [ProviderResponseCreateEvent] = []
        var updatedStates: [(UUID, ConversationState)] = []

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
        store.dependencies.chatWorkflow.requiresConnection = { true }
        store.dependencies.chatWorkflow.submit = { event in submissions.append(event) }
        store.dependencies.chatSelection.llmSelection = { nil }
        store.dependencies.chatRealtime.connectionState = { connectionState }
        store.dependencies.conversations.updateState = { id, state in
            updatedStates.append((id, state))
        }

        await store.send(.retryActiveInference)
        await Task.yield()
        XCTAssertTrue(submissions.isEmpty)

        connectionState = .connected
        await store.send(.retryActiveInference)
        await Task.yield()

        XCTAssertEqual(updatedStates.count, 1)
        XCTAssertEqual(submissions.count, 1)
        XCTAssertEqual(submissions.first?.conversation_id, conversationId)
    }
}
