import ComposableArchitecture
import Foundation
@testable import Valdis
import XCTest

/// Minimal unsafe sendable box for tests to avoid mutating captured `var`s in @Sendable closures (Swift 6).
final class UnsafeBox<T>: @unchecked Sendable {
    var value: T
    init(_ value: T) { self.value = value }
}

@MainActor
final class ChatListFeatureTests: XCTestCase {
    func testDuplicateLoadCancelsPreviousRequest() async {
        let requestIds: [UUID] = [
            UUID(uuidString: "00000000-0000-0000-0000-000000000001")!,
            UUID(uuidString: "00000000-0000-0000-0000-000000000002")!
        ]
        let requestIndex = UnsafeBox(0)
        let sentEvents = UnsafeBox([any RealtimeEvent]())
        let cancellation = CancellationRecorder()

        let store = TestStore(initialState: ChatListFeature.State()) {
            ChatListFeature()
        }
        store.exhaustivity = .off
        store.dependencies.uuid = .init {
            defer { requestIndex.value += 1 }
            return requestIds[requestIndex.value]
        }
        store.dependencies.chatRealtime.connectionState = { RealtimeAgentConnectionState.connected }
        store.dependencies.chatRealtime.send = { event in sentEvents.value.append(event) }
        store.dependencies.chatClock.sleep = { _ in }

        await store.send(.load)
        store.assert {
            $0.status = .loading
            $0.pendingRequestId = requestIds[0]
            $0.shouldRequestOnConnect = false
        }

        XCTAssertEqual(sentEvents.value.count, 1)
        XCTAssertTrue(sentEvents.value[0] is ConversationListRequestEvent)

        await store.send(.load)
        store.assert {
            $0.pendingRequestId = requestIds[1]
        }

        XCTAssertEqual(sentEvents.value.count, 2)
        XCTAssertTrue(sentEvents.value[1] is ConversationListRequestEvent)

        await Task.yield()
        // TODO: adjust cancellation assertion to non-async accessor
        let cancellationCount1 = await cancellation.value()
        XCTAssertEqual(cancellationCount1, 1)

        await store.send(.agent(.didClose)) {
            $0.status = .idle
            $0.pendingRequestId = nil
            $0.shouldRequestOnConnect = false
            $0.hasLoadedConversationList = false
        }
        await store.finish()
    }

    func testTimeoutCancelledOnDisconnectAndReload() async {
        let requestIds: [UUID] = [
            UUID(uuidString: "00000000-0000-0000-0000-000000000003")!,
            UUID(uuidString: "00000000-0000-0000-0000-000000000004")!
        ]
        let requestIndex = UnsafeBox(0)
        let cancellation = CancellationRecorder()
        let sentEvents = UnsafeBox([any RealtimeEvent]())

        let store = TestStore(initialState: ChatListFeature.State()) {
            ChatListFeature()
        }
        store.exhaustivity = .off
        store.dependencies.uuid = .init {
            defer { requestIndex.value += 1 }
            return requestIds[requestIndex.value]
        }
        store.dependencies.chatRealtime.connectionState = { RealtimeAgentConnectionState.connected }
        store.dependencies.chatRealtime.send = { event in sentEvents.value.append(event) }
        store.dependencies.chatClock.sleep = { _ in }

        await store.send(.load)
        store.assert {
            $0.status = .loading
            $0.pendingRequestId = requestIds[0]
            $0.shouldRequestOnConnect = false
        }

        await store.send(.reload)
        store.assert {
            $0.hasLoadedConversationList = false
            $0.status = .loading
            $0.pendingRequestId = requestIds[1]
        }

        await Task.yield()
        // TODO: adjust cancellation assertion to non-async accessor
        let cancellationCount1 = await cancellation.value()
        XCTAssertEqual(cancellationCount1, 1)

        await store.send(.agent(.didClose)) {
            $0.status = .idle
            $0.pendingRequestId = nil
            $0.shouldRequestOnConnect = false
            $0.hasLoadedConversationList = false
        }

        await Task.yield()
        // TODO: adjust cancellation assertion to non-async accessor
        let cancellationCount2 = await cancellation.value()
        XCTAssertEqual(cancellationCount2, 2)

        await store.finish()
    }

    func testListResponseAndSorting() async {
        let requestId = UUID(uuidString: "00000000-0000-0000-0000-000000000010")!
        let store = TestStore(initialState: ChatListFeature.State()) {
            ChatListFeature()
        }
        store.exhaustivity = .off
        store.dependencies.uuid = .init { requestId }
        store.dependencies.chatRealtime.connectionState = { RealtimeAgentConnectionState.connected }
        store.dependencies.chatRealtime.send = { _ in }
        store.dependencies.chatClock.sleep = { _ in }

        await store.send(.load)
        store.assert {
            $0.status = .loading
            $0.pendingRequestId = requestId
            $0.shouldRequestOnConnect = false
        }

        let first = ConversationDTO(
            id: UUID(uuidString: "10000000-0000-0000-0000-000000000000")!,
            title: "A",
            created_at: Date(timeIntervalSince1970: 100),
            last_activity_at: Date(timeIntervalSince1970: 200),
            state: .idle
        )
        let second = ConversationDTO(
            id: UUID(uuidString: "20000000-0000-0000-0000-000000000000")!,
            title: "B",
            created_at: Date(timeIntervalSince1970: 150),
            last_activity_at: Date(timeIntervalSince1970: 250),
            state: .idle
        )

        await store.send(.listResponse(.init(requestId: requestId, conversations: [first, second]))) {
            $0.status = .idle
            $0.pendingRequestId = nil
            $0.shouldRequestOnConnect = false
            $0.hasLoadedConversationList = true
            $0.conversations = [
                ChatListFeature.ConversationSummary(second),
                ChatListFeature.ConversationSummary(first)
            ]
        }

        await store.finish()
    }

    func testErrorMatchesPendingRequest() async {
        let requestId = UUID(uuidString: "00000000-0000-0000-0000-000000000020")!
        let store = TestStore(initialState: ChatListFeature.State()) {
            ChatListFeature()
        }
        store.exhaustivity = .off
        store.dependencies.uuid = .init { requestId }
        store.dependencies.chatRealtime.connectionState = { RealtimeAgentConnectionState.connected }
        store.dependencies.chatRealtime.send = { _ in }
        store.dependencies.chatClock.sleep = { _ in }

        await store.send(.load)
        store.assert {
            $0.status = .loading
            $0.pendingRequestId = requestId
            $0.shouldRequestOnConnect = false
        }

        await store.send(
            .listError(
                .init(
                    requestId: requestId,
                    message: "Something went wrong.",
                    type: RealtimeEventType.conversationListRequest.rawValue
                )
            )
        ) {
            $0.status = .error("Something went wrong.")
            $0.pendingRequestId = nil
            $0.hasLoadedConversationList = false
        }

        await store.finish()
    }

    func testConversationCreatedWithoutPayloadTriggersReload() async {
        let requestIds: [UUID] = [
            UUID(uuidString: "00000000-0000-0000-0000-000000000030")!,
            UUID(uuidString: "00000000-0000-0000-0000-000000000031")!
        ]
        let requestIndex = UnsafeBox(0)
        let connectionState = UnsafeBox(RealtimeAgentConnectionState.connected)
        let sentEvents = UnsafeBox([any RealtimeEvent]())
        let store = TestStore(initialState: ChatListFeature.State()) {
            ChatListFeature()
        }
        store.exhaustivity = .off
        store.dependencies.uuid = .init {
            defer { requestIndex.value += 1 }
            return requestIds[requestIndex.value]
        }
        store.dependencies.chatRealtime.connectionState = { connectionState.value }
        store.dependencies.chatRealtime.send = { event in sentEvents.value.append(event) }
        store.dependencies.chatClock.sleep = { _ in }

        await store.send(.load)
        store.assert {
            $0.status = .loading
            $0.pendingRequestId = requestIds[0]
            $0.shouldRequestOnConnect = false
        }

        await store.send(.listResponse(.init(requestId: requestIds[0], conversations: []))) {
            $0.status = .idle
            $0.pendingRequestId = nil
            $0.shouldRequestOnConnect = false
            $0.hasLoadedConversationList = true
            $0.conversations = []
        }

        await store.send(.conversationEvent(.created(nil))) {
            $0.hasLoadedConversationList = false
        }
        store.assert {
            $0.pendingRequestId = requestIds[1]
            $0.status = .loading
        }

        XCTAssertEqual(sentEvents.value.count, 2)
        XCTAssertTrue(sentEvents.value.last is ConversationListRequestEvent)

        connectionState.value = .connected

        await store.send(.agent(.didClose)) {
            $0.status = .idle
            $0.pendingRequestId = nil
            $0.shouldRequestOnConnect = false
            $0.hasLoadedConversationList = false
        }
        await store.finish()
    }

    func testRenameAndDeleteRequests() async {
        let sentEvents = UnsafeBox([any RealtimeEvent]())
        let store = TestStore(initialState: ChatListFeature.State()) {
            ChatListFeature()
        }
        store.exhaustivity = .off
        store.dependencies.chatRealtime.connectionState = { RealtimeAgentConnectionState.connected }
        store.dependencies.chatRealtime.send = { event in sentEvents.value.append(event) }
        store.dependencies.chatClock.sleep = { _ in }

        let conversationId = UUID(uuidString: "30000000-0000-0000-0000-000000000000")!

        await store.send(.renameConfirmed(id: conversationId, title: "  Hello  "))
        await store.send(.renameConfirmed(id: conversationId, title: "   "))
        await store.send(.deleteConfirmed(id: conversationId))

        XCTAssertEqual(sentEvents.value.count, 3)
        if let rename = sentEvents.value[0] as? ConversationRenameRequestEvent {
            XCTAssertEqual(rename.title, "Hello")
        } else {
            XCTFail("Expected rename event")
        }

        if let renameNil = sentEvents.value[1] as? ConversationRenameRequestEvent {
            XCTAssertNil(renameNil.title)
        } else {
            XCTFail("Expected rename event with nil title")
        }

        XCTAssertTrue(sentEvents.value[2] is ConversationDeleteRequestEvent)

        await store.finish()
    }

    func testLoadDefersUntilConnectionOpens() async {
        let requestIds: [UUID] = [
            UUID(uuidString: "00000000-0000-0000-0000-000000000040")!,
            UUID(uuidString: "00000000-0000-0000-0000-000000000041")!
        ]
        let requestIndex = UnsafeBox(0)
        let connectionState = UnsafeBox(RealtimeAgentConnectionState.disconnected)
        let sentEvents = UnsafeBox([any RealtimeEvent]())
        let store = TestStore(initialState: ChatListFeature.State()) {
            ChatListFeature()
        }
        store.exhaustivity = .off
        store.dependencies.uuid = .init {
            defer { requestIndex.value += 1 }
            return requestIds[requestIndex.value]
        }
        store.dependencies.chatRealtime.connectionState = { connectionState.value }
        store.dependencies.chatRealtime.send = { event in sentEvents.value.append(event) }
        store.dependencies.chatClock.sleep = { _ in }

        await store.send(.load)
        store.assert {
            $0.status = .loading
            $0.shouldRequestOnConnect = true
        }

        XCTAssertTrue(sentEvents.value.isEmpty)

        connectionState.value = .connected

        await store.send(.agent(.didOpen))
        store.assert {
            $0.pendingRequestId = requestIds[0]
            $0.status = .loading
            $0.shouldRequestOnConnect = false
        }

        XCTAssertEqual(sentEvents.value.count, 1)
        XCTAssertTrue(sentEvents.value[0] is ConversationListRequestEvent)

        await store.send(.agent(.didClose)) {
            $0.status = .idle
            $0.pendingRequestId = nil
            $0.shouldRequestOnConnect = false
            $0.hasLoadedConversationList = false
        }

        await store.finish()
    }
}
