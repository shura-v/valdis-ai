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

        let store = TestStore(initialState: ChatListFeature.State()) {
            ChatListFeature()
        }

        store.dependencies.conversations.listOrderedByActivity = { snapshots }
        store.dependencies.uuid = .init { UUID(uuidString: "10000000-0000-0000-0000-000000000000")! }

        var capturedRequestId: UUID?

        await store.send(.onAppear) { state in
            capturedRequestId = state.pendingRequestId
            XCTAssertNotNil(capturedRequestId)
            state.pendingRequestId = capturedRequestId
            state.status = .loading
            state.hasLoadedConversationList = false
        }

        guard let requestId = capturedRequestId else {
            XCTFail("Missing pending request identifier")
            return
        }

        let expectedResponse = ChatListFeature.ConversationListResponse(
            requestId: requestId,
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
        }
    }

    func testLoadConversationsFailure() async {
        struct TestError: Error {}

        let store = TestStore(initialState: ChatListFeature.State()) {
            ChatListFeature()
        }

        store.dependencies.conversations.listOrderedByActivity = { throw TestError() }
        store.dependencies.uuid = .init { UUID(uuidString: "20000000-0000-0000-0000-000000000000")! }

        var capturedRequestId: UUID?

        await store.send(.onAppear) { state in
            capturedRequestId = state.pendingRequestId
            XCTAssertNotNil(capturedRequestId)
            state.pendingRequestId = capturedRequestId
            state.status = .loading
            state.hasLoadedConversationList = false
        }

        guard let requestId = capturedRequestId else {
            XCTFail("Missing pending request identifier")
            return
        }

        let expectedError = ChatListFeature.ConversationListError(
            requestId: requestId,
            message: "Failed to load chats. Please try again.",
            type: RealtimeEventType.conversationListRequest.rawValue
        )

        await store.receive(.listError(expectedError)) { state in
            state.pendingRequestId = nil
            state.hasLoadedConversationList = false
            state.status = .error("Failed to load chats. Please try again.")
        }
    }
}

private extension ConversationSnapshot {
    func toDTO() -> ConversationDTO {
        ConversationDTO(snapshot: self)
    }
}
