import ComposableArchitecture
import Foundation
@testable import Valdis
import XCTest

@MainActor
final class ChatListFeatureTests: XCTestCase {
    func testDuplicateLoadCancelsPreviousRequest() async {
        let requestIds: [UUID] = [
            UUID(uuidString: "00000000-0000-0000-0000-000000000001")!,
            UUID(uuidString: "00000000-0000-0000-0000-000000000002")!
        ]
        var requestIndex = 0
        var sentEvents: [RealtimeEvent] = []
        let cancellation = CancellationRecorder()

        let store = TestStore(initialState: ChatListFeature.State()) {
            ChatListFeature()
        }
        store.dependencies.uuid = .init {
            defer { requestIndex += 1 }
            return requestIds[requestIndex]
        }
        store.dependencies.chatRealtime.connectionState = { @MainActor in .connected }
        store.dependencies.chatRealtime.send = { event in sentEvents.append(event) }
        store.dependencies.chatClock.sleep = { _ in
            try await withTaskCancellationHandler {
                try await Task.never()
            } onCancel: {
                await cancellation.increment()
            }
        }

        await store.send(.load)
        await store.receive(._connectionStateEvaluated(.connected, forceLoadingState: false)) {
            $0.status = .loading
            $0.pendingRequestId = requestIds[0]
            $0.shouldRequestOnConnect = false
        }

        XCTAssertEqual(sentEvents.count, 1)
        XCTAssertTrue(sentEvents[0] is ConversationListRequestEvent)

        await store.send(.load)
        await store.receive(._connectionStateEvaluated(.connected, forceLoadingState: false)) {
            $0.pendingRequestId = requestIds[1]
        }

        XCTAssertEqual(sentEvents.count, 2)
        XCTAssertTrue(sentEvents[1] is ConversationListRequestEvent)

        await Task.yield()
        XCTAssertEqual(await cancellation.value(), 1)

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
        var requestIndex = 0
        let cancellation = CancellationRecorder()
        var sentEvents: [RealtimeEvent] = []

        let store = TestStore(initialState: ChatListFeature.State()) {
            ChatListFeature()
        }
        store.dependencies.uuid = .init {
            defer { requestIndex += 1 }
            return requestIds[requestIndex]
        }
        store.dependencies.chatRealtime.connectionState = { @MainActor in .connected }
        store.dependencies.chatRealtime.send = { event in sentEvents.append(event) }
        store.dependencies.chatClock.sleep = { _ in
            try await withTaskCancellationHandler {
                try await Task.never()
            } onCancel: {
                await cancellation.increment()
            }
        }

        await store.send(.load)
        await store.receive(._connectionStateEvaluated(.connected, forceLoadingState: false)) {
            $0.status = .loading
            $0.pendingRequestId = requestIds[0]
            $0.shouldRequestOnConnect = false
        }

        await store.send(.reload)
        await store.receive(._connectionStateEvaluated(.connected, forceLoadingState: true)) {
            $0.hasLoadedConversationList = false
            $0.status = .loading
            $0.pendingRequestId = requestIds[1]
        }

        await Task.yield()
        XCTAssertEqual(await cancellation.value(), 1)

        await store.send(.agent(.didClose)) {
            $0.status = .idle
            $0.pendingRequestId = nil
            $0.shouldRequestOnConnect = false
            $0.hasLoadedConversationList = false
        }

        await Task.yield()
        XCTAssertEqual(await cancellation.value(), 2)

        await store.finish()
    }

    func testListResponseAndSorting() async {
        let requestId = UUID(uuidString: "00000000-0000-0000-0000-000000000010")!
        var requestIndex = 0
        let store = TestStore(initialState: ChatListFeature.State()) {
            ChatListFeature()
        }
        store.dependencies.uuid = .init {
            defer { requestIndex += 1 }
            return requestId
        }
        store.dependencies.chatRealtime.connectionState = { @MainActor in .connected }
        store.dependencies.chatRealtime.send = { _ in }
        store.dependencies.chatClock.sleep = { _ in }

        await store.send(.load)
        await store.receive(._connectionStateEvaluated(.connected, forceLoadingState: false)) {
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
        var requestIndex = 0
        let store = TestStore(initialState: ChatListFeature.State()) {
            ChatListFeature()
        }
        store.dependencies.uuid = .init {
            defer { requestIndex += 1 }
            return requestId
        }
        store.dependencies.chatRealtime.connectionState = { @MainActor in .connected }
        store.dependencies.chatRealtime.send = { _ in }
        store.dependencies.chatClock.sleep = { _ in }

        await store.send(.load)
        await store.receive(._connectionStateEvaluated(.connected, forceLoadingState: false)) {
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
        var requestIndex = 0
        var connectionState: RealtimeAgentConnectionState = .connected
        var sentEvents: [RealtimeEvent] = []
        let store = TestStore(initialState: ChatListFeature.State()) {
            ChatListFeature()
        }
        store.dependencies.uuid = .init {
            defer { requestIndex += 1 }
            return requestIds[requestIndex]
        }
        store.dependencies.chatRealtime.connectionState = { @MainActor in connectionState }
        store.dependencies.chatRealtime.send = { event in sentEvents.append(event) }
        store.dependencies.chatClock.sleep = { _ in }

        await store.send(.load)
        await store.receive(._connectionStateEvaluated(.connected, forceLoadingState: false)) {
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
        await store.receive(._connectionStateEvaluated(.connected, forceLoadingState: true)) {
            $0.pendingRequestId = requestIds[1]
            $0.status = .loading
        }

        XCTAssertEqual(sentEvents.count, 2)
        XCTAssertTrue(sentEvents.last is ConversationListRequestEvent)

        await store.send(.agent(.didClose)) {
            $0.status = .idle
            $0.pendingRequestId = nil
            $0.shouldRequestOnConnect = false
            $0.hasLoadedConversationList = false
        }
        await store.finish()
    }

    func testRenameAndDeleteRequests() async {
        var sentEvents: [RealtimeEvent] = []
        let store = TestStore(initialState: ChatListFeature.State()) {
            ChatListFeature()
        }
        store.dependencies.chatRealtime.connectionState = { @MainActor in .connected }
        store.dependencies.chatRealtime.send = { event in sentEvents.append(event) }
        store.dependencies.chatClock.sleep = { _ in }

        let conversationId = UUID(uuidString: "30000000-0000-0000-0000-000000000000")!

        await store.send(.renameConfirmed(id: conversationId, title: "  Hello  "))
        await store.send(.renameConfirmed(id: conversationId, title: "   "))
        await store.send(.deleteConfirmed(id: conversationId))

        XCTAssertEqual(sentEvents.count, 3)
        if let rename = sentEvents[0] as? ConversationRenameRequestEvent {
            XCTAssertEqual(rename.title, "Hello")
        } else {
            XCTFail("Expected rename event")
        }

        if let renameNil = sentEvents[1] as? ConversationRenameRequestEvent {
            XCTAssertNil(renameNil.title)
        } else {
            XCTFail("Expected rename event with nil title")
        }

        XCTAssertTrue(sentEvents[2] is ConversationDeleteRequestEvent)

        await store.finish()
    }

    func testLoadDefersUntilConnectionOpens() async {
        let requestIds: [UUID] = [
            UUID(uuidString: "00000000-0000-0000-0000-000000000040")!,
            UUID(uuidString: "00000000-0000-0000-0000-000000000041")!
        ]
        var requestIndex = 0
        var connectionState: RealtimeAgentConnectionState = .disconnected
        var sentEvents: [RealtimeEvent] = []
        let store = TestStore(initialState: ChatListFeature.State()) {
            ChatListFeature()
        }
        store.dependencies.uuid = .init {
            defer { requestIndex += 1 }
            return requestIds[requestIndex]
        }
        store.dependencies.chatRealtime.connectionState = { @MainActor in connectionState }
        store.dependencies.chatRealtime.send = { event in sentEvents.append(event) }
        store.dependencies.chatClock.sleep = { _ in }

        await store.send(.load)
        await store.receive(._connectionStateEvaluated(.disconnected, forceLoadingState: false)) {
            $0.status = .loading
            $0.shouldRequestOnConnect = true
        }

        XCTAssertTrue(sentEvents.isEmpty)

        connectionState = .connected

        await store.send(.agent(.didOpen))
        await store.receive(._connectionStateEvaluated(.connected, forceLoadingState: false)) {
            $0.pendingRequestId = requestIds[0]
            $0.status = .loading
            $0.shouldRequestOnConnect = false
        }

        XCTAssertEqual(sentEvents.count, 1)
        XCTAssertTrue(sentEvents[0] is ConversationListRequestEvent)

        await store.send(.agent(.didClose)) {
            $0.status = .idle
            $0.pendingRequestId = nil
            $0.shouldRequestOnConnect = false
            $0.hasLoadedConversationList = false
        }

        await store.finish()
    }
}
