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

        store.dependencies.capabilitySessions = .stub(currentState: nil)
        store.dependencies.conversationCommands = .init(
            rename: { _, _ in },
            delete: { _ in },
            requestList: { _ in }
        )
        store.dependencies.conversations.listOrderedByActivity = {
            try await withCheckedThrowingContinuation { continuation in
                Task<Void, Never> { @Sendable () async -> Void in
                    await listContinuation.store(continuation)
                }
            }
        }
        store.dependencies.uuid = IdGenerator { expectedRequestId }

        await store.send(.onAppear)

        await store.receive(._startListRequest(forceLoadingState: false, isAgentConnected: false)) { state in
            state.pendingRequestId = expectedRequestId
            state.hasLoadedConversationList = false
            state.shouldRequestOnConnect = true
            state.isAgentConnected = false
            state.status = .loading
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
            state.conversations = IdentifiedArray(uniqueElements: expectedSummaries)
            state.shouldRequestOnConnect = true
            state.isAgentConnected = false
            state.status = .idle
        }
    }

    func testLoadConversationsFailure() async {
        struct TestError: Error {}

        let listContinuation = ContinuationBox<[ConversationSnapshot]>()
        let expectedRequestId = UUID(uuidString: "20000000-0000-0000-0000-000000000000")!
        let store = TestStore(initialState: ChatListFeature.State()) {
            ChatListFeature()
        }

        store.dependencies.capabilitySessions = .stub(currentState: nil)
        store.dependencies.conversationCommands = .init(
            rename: { _, _ in },
            delete: { _ in },
            requestList: { _ in }
        )
        store.dependencies.conversations.listOrderedByActivity = {
            try await withCheckedThrowingContinuation { continuation in
                Task<Void, Never> { @Sendable () async -> Void in
                    await listContinuation.store(continuation)
                }
            }
        }
        store.dependencies.uuid = IdGenerator { expectedRequestId }

        await store.send(.onAppear)

        await store.receive(._startListRequest(forceLoadingState: false, isAgentConnected: false)) { state in
            state.pendingRequestId = expectedRequestId
            state.hasLoadedConversationList = false
            state.shouldRequestOnConnect = true
            state.isAgentConnected = false
            state.status = .loading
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
            state.shouldRequestOnConnect = true
            state.isAgentConnected = false
            state.status = .error("Failed to load chats. Please try again.")
        }
    }

    func testLoadConversationsSendsRealtimeRequestWhenConnected() async {
        let expectedRequestId = UUID(uuidString: "30000000-0000-0000-0000-000000000000")!
        let store = TestStore(initialState: ChatListFeature.State()) {
            ChatListFeature()
        }

        let provider = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .serverBacked,
            label: "Provider",
            baseURL: "https://example.com"
        )
        let connectedState = SessionState(
            capability: .llm,
            connectionId: UUID(),
            provider: provider,
            phase: .connected,
            lastTransitionAt: .init(),
            failure: nil
        )

        store.dependencies.capabilitySessions = .stub(currentState: connectedState)
        let capturedRequest = LockedValue<UUID?>(nil)
        store.dependencies.conversationCommands = .init(
            rename: { _, _ in },
            delete: { _ in },
            requestList: { requestId in
                capturedRequest.set(requestId)
            }
        )
        store.dependencies.conversations.listOrderedByActivity = {
            []
        }
        store.dependencies.uuid = IdGenerator { expectedRequestId }

        await store.send(.onAppear)

        await store.receive(._startListRequest(forceLoadingState: false, isAgentConnected: true)) { state in
            state.pendingRequestId = expectedRequestId
            state.hasLoadedConversationList = false
            state.shouldRequestOnConnect = false
            state.isAgentConnected = true
            state.status = .loading
        }

        let expectedResponse = ChatListFeature.ConversationListResponse(
            requestId: expectedRequestId,
            conversations: []
        )

        await store.receive(.listResponse(expectedResponse)) { state in
            state.pendingRequestId = nil
            state.hasLoadedConversationList = true
            state.shouldRequestOnConnect = false
            state.conversations = []
            state.status = .idle
        }

        XCTAssertEqual(capturedRequest.get(), expectedRequestId)
    }

    func testRenameConfirmedUsesConversationCommands() async {
        let conversationID = UUID()
        let expectation = expectation(description: "rename called")
        let capture = LockedValue<(UUID, String?)?>(nil)

        let store = TestStore(initialState: ChatListFeature.State()) {
            ChatListFeature()
        }

        store.dependencies.conversationCommands = .init(
            rename: { id, title in
                capture.set((id, title))
                expectation.fulfill()
            },
            delete: { _ in },
            requestList: { _ in }
        )

        await store.send(.renameConfirmed(id: conversationID, title: "  Hello  "))
        await fulfillment(of: [expectation], timeout: 0.1)
        await store.finish()

        let recorded = capture.get()
        XCTAssertEqual(recorded?.0, conversationID)
        XCTAssertEqual(recorded?.1, "Hello")
    }

    func testRenameConfirmedNormalizesEmptyStringsToNil() async {
        let conversationID = UUID()
        let expectation = expectation(description: "rename called")
        let capture = LockedValue<(UUID, String?)?>(nil)

        let store = TestStore(initialState: ChatListFeature.State()) {
            ChatListFeature()
        }

        store.dependencies.conversationCommands = .init(
            rename: { id, title in
                capture.set((id, title))
                expectation.fulfill()
            },
            delete: { _ in },
            requestList: { _ in }
        )

        await store.send(.renameConfirmed(id: conversationID, title: "   "))
        await fulfillment(of: [expectation], timeout: 0.1)
        await store.finish()

        let recorded = capture.get()
        XCTAssertEqual(recorded?.0, conversationID)
        XCTAssertNil(recorded?.1)
    }

    func testDeleteConfirmedUsesConversationCommands() async {
        let conversationID = UUID()
        let expectation = expectation(description: "delete called")
        let capture = LockedValue<UUID?>(nil)

        let store = TestStore(initialState: ChatListFeature.State()) {
            ChatListFeature()
        }

        store.dependencies.conversationCommands = .init(
            rename: { _, _ in },
            delete: { id in
                capture.set(id)
                expectation.fulfill()
            },
            requestList: { _ in }
        )

        await store.send(.deleteConfirmed(id: conversationID))
        await fulfillment(of: [expectation], timeout: 0.1)
        await store.finish()

        XCTAssertEqual(capture.get(), conversationID)
    }
}

private extension ConversationSnapshot {
    func toDTO() -> ConversationDTO {
        ConversationDTO(snapshot: self)
    }
}

private extension CapabilitySessionsClient {
    static func stub(currentState: SessionState?) -> Self {
        Self(
            current: { capability in
                guard capability == .llm else { return nil }
                return currentState
            },
            observeStream: { _, _ in AsyncStream { continuation in continuation.finish() } },
            withLlmSession: { _, _ in },
            withLlmLease: { _, _ in },
            withSttSession: { _, _ in },
            withTtsSession: { _, _ in },
            withHistorySession: { _, _ in },
            addBeforeDisconnectHook: { _, _ in nil },
            removeBeforeDisconnectHook: { _ in },
            updateSelection: { _ in },
            reset: { _ in }
        )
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
