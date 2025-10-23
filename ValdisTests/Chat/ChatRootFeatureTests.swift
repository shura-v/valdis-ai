import ComposableArchitecture
import Foundation
@testable import Valdis
import XCTest

@MainActor
final class ChatRootFeatureTests: XCTestCase {
    func testRealtimeOpenBootstrapsListAndPrimarySync() async {
        let listRequestFirst = UUID(uuidString: "00000000-0000-0000-0000-000000000101")!
        let listRequestSecond = UUID(uuidString: "00000000-0000-0000-0000-000000000102")!

        var uuidValues = [listRequestFirst, listRequestSecond].makeIterator()
        var connectionState: RealtimeAgentConnectionState = .disconnected
        var emittedEvents: [RealtimeEvent] = []

        let opened = AsyncStream<Void>.makeStream()
        let closed = AsyncStream<Void>.makeStream()
        let events = AsyncStream<RealtimeEvent>.makeStream()

        let store = TestStore(
            initialState: ChatRootFeature.State(
                list: .init(),
                conversation: .init()
            )
        ) {
            ChatRootFeature()
        }

        store.dependencies.uuid = .init { uuidValues.next()! }
        store.dependencies.chatRealtime.connectionState = { connectionState }
        store.dependencies.chatRealtime.opened = { opened.stream }
        store.dependencies.chatRealtime.closed = { closed.stream }
        store.dependencies.chatRealtime.events = { events.stream }
        store.dependencies.chatRealtime.send = { event in
            emittedEvents.append(event)
        }
        store.dependencies.chatRealtime.waitUntilConnected = { _ in true }
        store.dependencies.chatWorkflow.requiresConnection = { false }
        store.dependencies.chatWorkflow.submit = { _ in }
        store.dependencies.chatSelection.llmSelection = { nil }
        store.dependencies.chatSettings.setActiveConversationId = { _ in }
        store.dependencies.conversations.createWithId = { _, _, _, _ in }
        store.dependencies.conversations.markActivity = { _, _ in }
        store.dependencies.conversations.updateState = { _, _ in }
        store.dependencies.messages.upsert = { _ in }
        store.dependencies.messages.importMessages = { _ in }
        store.dependencies.messages.highestAcknowledgedSequence = { _, _ in 0 }
        store.dependencies.chatClock.sleep = { _ in }
        store.dependencies.date = .init { Date(timeIntervalSince1970: 1_000) }

        await store.send(.onAppear) {
            $0.isObservingRealtime = true
        }
        await store.receive(.list(.onAppear)) {
            $0.list.status = .loading
            $0.list.shouldRequestOnConnect = true
        }

        connectionState = .connected
        opened.continuation.yield()

        await store.receive(.realtimeOpened)
        await store.receive(.list(.agent(.didOpen))) {
            $0.list.status = .loading
            $0.list.pendingRequestId = listRequestFirst
            $0.list.shouldRequestOnConnect = false
        }
        await store.receive(.conversation(.agent(.didOpen))) {
            $0.conversation.hasRequestedPrimarySync = true
        }
        await store.receive(.conversation(.delegate(.requestPrimarySync)))
        await store.receive(.list(.load)) {
            $0.list.pendingRequestId = listRequestSecond
        }

        await Task.yield()

        let listRequests = emittedEvents.compactMap { $0 as? ConversationListRequestEvent }
        XCTAssertEqual(listRequests.map(\.request_id), [listRequestFirst, listRequestSecond])

        await store.send(.onDisappear) {
            $0.isObservingRealtime = false
        }
        await store.finish()
    }

    func testConversationDelegateListResponsePropagation() async {
        let requestId = UUID(uuidString: "00000000-0000-0000-0000-000000000201")!
        let first = ConversationDTO(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000000211")!,
            title: "Test",
            created_at: Date(timeIntervalSince1970: 10),
            last_activity_at: Date(timeIntervalSince1970: 20),
            state: .idle
        )

        let response = ChatListFeature.ConversationListResponse(
            requestId: requestId,
            conversations: [first]
        )

        let store = TestStore(
            initialState: ChatRootFeature.State(
                list: .init(status: .loading, pendingRequestId: requestId, shouldRequestOnConnect: false),
                conversation: .init()
            )
        ) {
            ChatRootFeature()
        }

        store.dependencies.chatRealtime.opened = { AsyncStream { $0.finish() } }
        store.dependencies.chatRealtime.closed = { AsyncStream { $0.finish() } }
        store.dependencies.chatRealtime.events = { AsyncStream { $0.finish() } }

        await store.send(.conversation(.delegate(.listResponse(response))))
        await store.receive(.list(.listResponse(response))) {
            $0.list.status = .idle
            $0.list.pendingRequestId = nil
            $0.list.hasLoadedConversationList = true
            $0.list.conversations = [ChatListFeature.ConversationSummary(first)]
        }

        await store.finish()
    }

    func testRealtimeClosedCancelsChildWork() async {
        let listRequestId = UUID(uuidString: "00000000-0000-0000-0000-000000000301")!
        let conversationId = UUID(uuidString: "00000000-0000-0000-0000-000000000302")!
        let historyRequestId = UUID(uuidString: "00000000-0000-0000-0000-000000000303")!

        let store = TestStore(
            initialState: ChatRootFeature.State(
                list: .init(
                    status: .loading,
                    pendingRequestId: listRequestId,
                    shouldRequestOnConnect: true
                ),
                conversation: .init(
                    mode: .loading,
                    activeConversationId: conversationId,
                    pendingHistory: .init(
                        id: historyRequestId,
                        conversationId: conversationId,
                        fromSeq: nil
                    ),
                    awaitingConversationCreation: [conversationId],
                    hasRequestedPrimarySync: true
                )
            )
        ) {
            ChatRootFeature()
        }

        store.dependencies.chatRealtime.opened = { AsyncStream { $0.finish() } }
        store.dependencies.chatRealtime.closed = { AsyncStream { $0.finish() } }
        store.dependencies.chatRealtime.events = { AsyncStream { $0.finish() } }

        await store.send(.realtimeClosed)
        await store.receive(.list(.agent(.didClose))) {
            $0.list.status = .idle
            $0.list.pendingRequestId = nil
            $0.list.shouldRequestOnConnect = false
            $0.list.hasLoadedConversationList = false
        }
        await store.receive(.conversation(.agent(.didClose))) {
            $0.conversation.pendingHistory = nil
            $0.conversation.shouldFlushBufferAfterHistory = false
            $0.conversation.mode = .idle
            $0.conversation.hasRequestedPrimarySync = false
        }

        await store.finish()
    }

    func testPrimarySyncReloadCancelsInFlightRequest() async {
        let firstRequest = UUID(uuidString: "00000000-0000-0000-0000-000000000401")!
        let secondRequest = UUID(uuidString: "00000000-0000-0000-0000-000000000402")!

        var uuidValues = [secondRequest].makeIterator()
        let cancellation = CancellationRecorder()
        var emittedEvents: [RealtimeEvent] = []

        let store = TestStore(
            initialState: ChatRootFeature.State(
                list: .init(
                    status: .loading,
                    pendingRequestId: firstRequest,
                    shouldRequestOnConnect: false
                ),
                conversation: .init()
            )
        ) {
            ChatRootFeature()
        }

        store.dependencies.uuid = .init { uuidValues.next()! }
        store.dependencies.chatRealtime.connectionState = { .connected }
        store.dependencies.chatRealtime.opened = { AsyncStream { $0.finish() } }
        store.dependencies.chatRealtime.closed = { AsyncStream { $0.finish() } }
        store.dependencies.chatRealtime.events = { AsyncStream { $0.finish() } }
        store.dependencies.chatRealtime.send = { event in
            emittedEvents.append(event)
        }
        store.dependencies.chatClock.sleep = { _ in
            try await withTaskCancellationHandler {
                try await Task.never()
            } onCancel: {
                Task { await cancellation.increment() }
            }
        }

        await store.send(.conversation(.delegate(.requestPrimarySync)))
        await store.receive(.list(.load)) {
            $0.list.pendingRequestId = secondRequest
        }

        await Task.yield()

        let recorded = await cancellation.value()
        XCTAssertEqual(recorded, 1)
        XCTAssertEqual(
            emittedEvents.compactMap { $0 as? ConversationListRequestEvent }.last?.request_id,
            secondRequest
        )

        await store.finish()
    }
}

