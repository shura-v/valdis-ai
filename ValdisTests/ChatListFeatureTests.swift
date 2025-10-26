import ComposableArchitecture
import XCTest
@testable import Valdis

@MainActor
final class ChatListFeatureTests: XCTestCase {
    func testLoadConversationsSuccess() async {
        let snapshots: [ConversationSnapshot] = [
            ConversationSnapshot(
                id: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!,
                title: "First",
                createdAt: Date(timeIntervalSince1970: 1_700_000_000),
                lastActivityAt: Date(timeIntervalSince1970: 1_700_000_100),
                state: .idle,
                isDeleted: false
            ),
            ConversationSnapshot(
                id: UUID(uuidString: "00000000-0000-0000-0000-000000000002")!,
                title: "Second",
                createdAt: Date(timeIntervalSince1970: 1_700_000_200),
                lastActivityAt: Date(timeIntervalSince1970: 1_700_000_300),
                state: .sending,
                isDeleted: false
            )
        ]

        let listContinuation = ContinuationBox<[ConversationSnapshot]>()
        let expectedRequestId = UUID(uuidString: "10000000-0000-0000-0000-000000000000")!
        let store = TestStore(initialState: ChatListFeature.State()) {
            ChatListFeature()
        }

        store.dependencies.chatRealtime.connectionState = { .disconnected }
        store.dependencies.conversations.listOrderedByActivity = {
            try await withCheckedThrowingContinuation { continuation in
                Task<Void, Never> { @Sendable () async -> Void in
                    await listContinuation.store(continuation)
                }
            }
        }
        store.dependencies.uuid = UUIDGenerator(generate: { expectedRequestId })

        await store.send(.onAppear)

        await store.receive(._startListRequest(forceLoadingState: false, isAgentConnected: false)) { state in
            state.pendingRequestId = expectedRequestId
            state.status = .loading
            state.hasLoadedConversationList = false
            state.shouldRequestOnConnect = true
            state.isAgentConnected = false
        }

        XCTAssertEqual(store.state.pendingRequestId, expectedRequestId)

        await listContinuation.resume(returning: snapshots)

        let expectedResponse = ChatListFeature.ConversationListResponse(
            requestId: expectedRequestId,
            conversations: snapshots.map(ConversationDTO.init)
        )

        let expectedSummaries = snapshots
            .sorted { lhs, rhs in
                if lhs.lastActivityAt != rhs.lastActivityAt {
                    return lhs.lastActivityAt > rhs.lastActivityAt
                }
                if lhs.createdAt != rhs.createdAt {
                    return lhs.createdAt > rhs.createdAt
                }
                return lhs.id.uuidString.lowercased() < rhs.id.uuidString.lowercased()
            }
            .map { ChatListFeature.ConversationSummary($0.toDTO()) }

        await store.receive(.listResponse(expectedResponse)) { state in
            state.pendingRequestId = nil
            state.hasLoadedConversationList = true
            state.status = .idle
            state.conversations = IdentifiedArray(uniqueElements: expectedSummaries)
            state.shouldRequestOnConnect = true
            state.isAgentConnected = false
        }
    }

    func testLoadConversationsFailure() async {
        struct TestError: Error {}

        let listContinuation = ContinuationBox<[ConversationSnapshot]>()
        let expectedRequestId = UUID(uuidString: "20000000-0000-0000-0000-000000000000")!
        let store = TestStore(initialState: ChatListFeature.State()) {
            ChatListFeature()
        }

        store.dependencies.chatRealtime.connectionState = { .disconnected }
        store.dependencies.conversations.listOrderedByActivity = {
            try await withCheckedThrowingContinuation { continuation in
                Task<Void, Never> { @Sendable () async -> Void in
                    await listContinuation.store(continuation)
                }
            }
        }
        store.dependencies.uuid = UUIDGenerator(generate: { expectedRequestId })

        await store.send(.onAppear)

        await store.receive(._startListRequest(forceLoadingState: false, isAgentConnected: false)) { state in
            state.pendingRequestId = expectedRequestId
            state.status = .loading
            state.hasLoadedConversationList = false
            state.shouldRequestOnConnect = true
            state.isAgentConnected = false
        }

        XCTAssertEqual(store.state.pendingRequestId, expectedRequestId)

        await listContinuation.resume(throwing: TestError())

        let expectedError = ChatListFeature.ConversationListError(
            requestId: expectedRequestId,
            message: "Failed to load chats. Please try again.",
            type: RealtimeEventType.conversationListRequest.rawValue
        )

        await store.receive(.listError(expectedError)) { state in
            state.pendingRequestId = nil
            state.hasLoadedConversationList = false
            state.status = .error("Failed to load chats. Please try again.")
            state.shouldRequestOnConnect = true
            state.isAgentConnected = false
        }
    }

    func testLoadConversationsSendsRealtimeRequestWhenConnected() async {
        let expectedRequestId = UUID(uuidString: "30000000-0000-0000-0000-000000000000")!
        let store = TestStore(initialState: ChatListFeature.State()) {
            ChatListFeature()
        }

        store.dependencies.chatRealtime.connectionState = { .connected }
        var capturedEvent: ConversationListRequestEvent?
        store.dependencies.chatRealtime.send = { event in
            guard let request = event as? ConversationListRequestEvent else {
                XCTFail("Unexpected event type: \(event)")
                return
            }
            capturedEvent = request
        }
        store.dependencies.conversations.listOrderedByActivity = {
            []
        }
        store.dependencies.uuid = UUIDGenerator(generate: { expectedRequestId })

        await store.send(.onAppear)

        await store.receive(._startListRequest(forceLoadingState: false, isAgentConnected: true)) { state in
            state.pendingRequestId = expectedRequestId
            state.status = .loading
            state.hasLoadedConversationList = false
            state.shouldRequestOnConnect = false
            state.isAgentConnected = true
        }

        let expectedResponse = ChatListFeature.ConversationListResponse(
            requestId: expectedRequestId,
            conversations: []
        )

        await store.receive(.listResponse(expectedResponse)) { state in
            state.pendingRequestId = nil
            state.hasLoadedConversationList = true
            state.shouldRequestOnConnect = false
            state.status = .idle
            state.conversations = []
        }

        XCTAssertEqual(capturedEvent?.request_id, expectedRequestId)
    }
}

private extension ConversationSnapshot {
    func toDTO() -> ConversationDTO {
        ConversationDTO(snapshot: self)
    }
}

private actor ContinuationBox<Value: Sendable> {
    private var continuation: CheckedContinuation<Value, Error>?

    func store(_ continuation: CheckedContinuation<Value, Error>) {
        self.continuation = continuation
    }

    func resume(returning value: Value) {
        guard let continuation else { return }
        self.continuation = nil
        continuation.resume(returning: value)
    }

    func resume(throwing error: Error) {
        guard let continuation else { return }
        self.continuation = nil
        continuation.resume(throwing: error)
    }
}
