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
                state: .streaming,
                isDeleted: false
            )
        ]

        let listContinuation = ContinuationBox<[ConversationSnapshot]>()
        let expectedRequestId = UUID(uuidString: "10000000-0000-0000-0000-000000000000")!
        let payloadLimit = 1_234_567
        let store = TestStore(initialState: ChatListFeature.State()) {
            ChatListFeature()
        }
        store.dependencies.sessionPolicy = SessionPolicy(realtimePayloadLimitBytes: payloadLimit)
        store.dependencies.conversationTitleGenerator = .testValue
        store.dependencies.conversationTitleGenerator = .testValue
        store.dependencies.conversationTitleGenerator = .testValue
        store.dependencies.conversationTitleGenerator = .testValue
        store.dependencies.conversationTitleGenerator = .testValue
        store.dependencies.conversationTitleGenerator = .testValue
        store.dependencies.conversationTitleGenerator = .testValue
        let imported = LockIsolated<[ConversationDTO]?>(nil)

        store.dependencies.conversationCommands = .init(
            rename: { _, _ in },
            delete: { _ in },
            requestList: { _, _ in }
        )
        store.dependencies.conversations.listOrderedByActivity = {
            try await withCheckedThrowingContinuation { continuation in
                Task<Void, Never> { @Sendable () async -> Void in
                    await listContinuation.store(continuation)
                }
            }
        }
        store.dependencies.conversations.importConversations = { dtos in
            imported.withValue { $0 = dtos }
        }
        store.dependencies.uuid = IdGenerator { expectedRequestId }

        await store.send(.onAppear)

        await store.receive(._startListRequest(forceLoadingState: false)) { state in
            state.pendingRequestId = expectedRequestId
            state.hasLoadedConversationList = false
            state.status = .loading
        }

        XCTAssertEqual(store.state.pendingRequestId, expectedRequestId)

        await listContinuation.resume(returning: snapshots)

        let expectedResponse = ChatListFeature.ConversationListResponse(
            requestId: expectedRequestId,
            conversations: snapshots.map(ConversationDTO.init),
            hasMore: false
        )

        await store.receive(.listResponse(expectedResponse)) { state in
            state.pendingRequestId = nil
            state.hasLoadedConversationList = true
            state.status = .idle
        }

        await store.finish()

        let recorded = imported.withValue { $0 }
        XCTAssertEqual(recorded, expectedResponse.conversations)
    }

    func testPartialConversationListResponsesKeepPendingUntilFinalChunk() async {
        let requestId = UUID(uuidString: "90000000-0000-0000-0000-000000000000")!
        var initialState = ChatListFeature.State()
        initialState.pendingRequestId = requestId
        initialState.status = .loading

        let store = TestStore(initialState: initialState) {
            ChatListFeature()
        }
        store.dependencies.conversationTitleGenerator = .testValue
        store.dependencies.conversations.importConversations = { _ in }

        let interimResponse = ChatListFeature.ConversationListResponse(
            requestId: requestId,
            conversations: [],
            hasMore: true
        )

        await store.send(.listResponse(interimResponse)) {
            $0.hasLoadedConversationList = true
            $0.status = .loading
            $0.pendingRequestId = requestId
        }

        let finalResponse = ChatListFeature.ConversationListResponse(
            requestId: requestId,
            conversations: [],
            hasMore: false
        )

        await store.send(.listResponse(finalResponse)) {
            $0.hasLoadedConversationList = true
            $0.status = .idle
            $0.pendingRequestId = nil
        }
    }

    func testAdditionalChunkAfterCompletionIsIgnored() async {
        let requestId = UUID(uuidString: "a0000000-0000-0000-0000-000000000000")!
        var initialState = ChatListFeature.State()
        initialState.pendingRequestId = requestId
        initialState.status = .loading

        let store = TestStore(initialState: initialState) {
            ChatListFeature()
        }
        store.dependencies.conversationTitleGenerator = .testValue
        store.dependencies.conversations.importConversations = { _ in }

        let finalResponse = ChatListFeature.ConversationListResponse(
            requestId: requestId,
            conversations: [],
            hasMore: false
        )

        await store.send(.listResponse(finalResponse)) {
            $0.hasLoadedConversationList = true
            $0.status = .idle
            $0.pendingRequestId = nil
        }

        let unexpectedResponse = ChatListFeature.ConversationListResponse(
            requestId: requestId,
            conversations: [],
            hasMore: false
        )

        await store.send(.listResponse(unexpectedResponse))
    }

    func testTransportDisconnectedPreventsLoadRequests() async {
        let store = TestStore(initialState: ChatListFeature.State()) {
            ChatListFeature()
        }
        store.dependencies.conversationTitleGenerator = .testValue

        await store.send(.transportDisconnected) {
            $0.isTransportBlocked = true
            $0.pendingRequestId = nil
            $0.hasLoadedConversationList = false
            $0.status = .idle
        }

        await store.send(.load)
    }

    func testTransportReconnectedAllowsLoadRequests() async {
        let expectedRequestId = UUID(uuidString: "b0000000-0000-0000-0000-000000000000")!
        let store = TestStore(initialState: ChatListFeature.State(isTransportBlocked: true)) {
            ChatListFeature()
        }
        store.dependencies.conversationTitleGenerator = .testValue
        store.dependencies.conversationCommands = .init(
            rename: { _, _ in },
            delete: { _ in },
            requestList: { _, _ in }
        )
        store.dependencies.conversations.listOrderedByActivity = { [] }
        store.dependencies.conversations.importConversations = { _ in }
        store.dependencies.uuid = IdGenerator { expectedRequestId }

        await store.send(.transportReconnected) {
            $0.isTransportBlocked = false
        }

        await store.send(.load)

        await store.receive(._startListRequest(forceLoadingState: false)) { state in
            state.pendingRequestId = expectedRequestId
            state.hasLoadedConversationList = false
            state.status = .loading
        }

        let localResponse = ChatListFeature.ConversationListResponse(
            requestId: expectedRequestId,
            conversations: [],
            hasMore: false
        )

        await store.receive(.listResponse(localResponse)) { state in
            state.pendingRequestId = nil
            state.hasLoadedConversationList = true
            state.status = .idle
        }
    }

    func testRetryTransportStartsManualRefresh() async {
        let expectedRequestId = UUID(uuidString: "b1000000-0000-0000-0000-000000000000")!
        let store = TestStore(initialState: ChatListFeature.State(isTransportBlocked: true)) {
            ChatListFeature()
        }
        store.dependencies.conversationTitleGenerator = .testValue
        store.dependencies.conversationCommands = .init(
            rename: { _, _ in },
            delete: { _ in },
            requestList: { _, _ in }
        )
        store.dependencies.conversations.listOrderedByActivity = { [] }
        store.dependencies.uuid = IdGenerator { expectedRequestId }

        await store.send(.retryTransport) {
            $0.isManualTransportRetryInFlight = true
        }

        await store.receive(._startListRequest(forceLoadingState: false)) { state in
            state.pendingRequestId = expectedRequestId
            state.hasLoadedConversationList = false
            state.status = .loading
        }

        let finalResponse = ChatListFeature.ConversationListResponse(
            requestId: expectedRequestId,
            conversations: [],
            hasMore: false
        )

        await store.receive(.listResponse(finalResponse)) { state in
            state.pendingRequestId = nil
            state.hasLoadedConversationList = true
            state.status = .idle
            state.isManualTransportRetryInFlight = false
            state.isTransportBlocked = false
        }
    }

    func testTransportDisconnectedAfterManualRetrySurfacesGuidance() async {
        let expectedRequestId = UUID(uuidString: "b2000000-0000-0000-0000-000000000000")!
        let store = TestStore(initialState: ChatListFeature.State(isTransportBlocked: true)) {
            ChatListFeature()
        }
        store.dependencies.conversationTitleGenerator = .testValue
        store.dependencies.conversationCommands = .init(
            rename: { _, _ in },
            delete: { _ in },
            requestList: { _, _ in }
        )
        store.dependencies.conversations.listOrderedByActivity = {
            try await Task.never()
        }
        store.dependencies.uuid = IdGenerator { expectedRequestId }

        await store.send(.retryTransport) {
            $0.isManualTransportRetryInFlight = true
        }

        await store.receive(._startListRequest(forceLoadingState: false)) { state in
            state.pendingRequestId = expectedRequestId
            state.hasLoadedConversationList = false
            state.status = .loading
        }

        await store.send(.transportDisconnected) { state in
            state.isTransportBlocked = true
            state.pendingRequestId = nil
            state.hasLoadedConversationList = false
            state.status = .error(ChatListFeatureCopy.transportRetryGuidance)
            state.isManualTransportRetryInFlight = false
        }

    }

    func testLoadConversationsFailure() async {
        struct TestError: Error {}

        let listContinuation = ContinuationBox<[ConversationSnapshot]>()
        let expectedRequestId = UUID(uuidString: "20000000-0000-0000-0000-000000000000")!
        let store = TestStore(initialState: ChatListFeature.State()) {
            ChatListFeature()
        }
        store.dependencies.conversationTitleGenerator = .testValue

        store.dependencies.conversationCommands = .init(
            rename: { _, _ in },
            delete: { _ in },
            requestList: { _, _ in }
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

        await store.receive(._startListRequest(forceLoadingState: false)) { state in
            state.pendingRequestId = expectedRequestId
            state.hasLoadedConversationList = false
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
            state.status = .error("Failed to load chats. Please try again.")
        }
    }

    func testLoadConversationsSendsRealtimeRequestWhenConnected() async {
        let expectedRequestId = UUID(uuidString: "30000000-0000-0000-0000-000000000000")!
        let payloadLimit = 1_234_567
        let store = TestStore(initialState: ChatListFeature.State()) {
            ChatListFeature()
        }
        store.dependencies.sessionPolicy = SessionPolicy(realtimePayloadLimitBytes: payloadLimit)

        let provider = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .serverBacked,
            label: "Provider",
            baseURL: "https://example.com"
        )
        let connectedState = SessionState(
            capability: .llm,
            provider: provider,
            phase: .connected,
            failure: nil
        )

        let capturedRequest = LockedValue<UUID?>(nil)
        store.dependencies.conversationCommands = .init(
            rename: { _, _ in },
            delete: { _ in },
            requestList: { requestId, limit in
                capturedRequest.set(requestId)
                XCTAssertEqual(limit, payloadLimit)
            }
        )
        store.dependencies.conversations.listOrderedByActivity = {
            []
        }
        let imported = LockIsolated<[ConversationDTO]?>(nil)
        store.dependencies.conversations.importConversations = { dtos in
            imported.withValue { $0 = dtos }
        }
        store.dependencies.uuid = IdGenerator { expectedRequestId }

        await store.send(.sessionConnectivityChanged(connectedState)) {
            $0.sessionState = connectedState
        }

        await store.receive(._startListRequest(forceLoadingState: true)) { state in
            state.pendingRequestId = expectedRequestId
            state.status = .loading
        }

        let localResponse = ChatListFeature.ConversationListResponse(
            requestId: expectedRequestId,
            conversations: [],
            hasMore: true
        )

        await store.receive(.listResponse(localResponse)) { state in
            state.pendingRequestId = expectedRequestId
            state.hasLoadedConversationList = true
            state.status = .loading
        }

        let remoteResponse = ChatListFeature.ConversationListResponse(
            requestId: expectedRequestId,
            conversations: [],
            hasMore: false
        )

        await store.send(.listResponse(remoteResponse)) { state in
            state.pendingRequestId = nil
            state.status = .idle
        }

        await store.finish()

        XCTAssertEqual(capturedRequest.get(), expectedRequestId)
        let recorded = imported.withValue { $0 }
        XCTAssertEqual(recorded?.count, 0)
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
            requestList: { _, _ in }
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
            requestList: { _, _ in }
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
            requestList: { _, _ in }
        )

        await store.send(.deleteConfirmed(id: conversationID))
        await fulfillment(of: [expectation], timeout: 0.1)
        await store.finish()

        XCTAssertEqual(capture.get(), conversationID)
    }

    func testRegenerateTitleUsesGenerator() async {
        let conversationID = UUID()
        let captured = LockIsolated<[UUID]>([])

        let store = TestStore(initialState: ChatListFeature.State()) {
            ChatListFeature()
        }
        store.dependencies.conversationTitleGenerator = .init { id, force in
            captured.withValue { $0.append(id) }
            XCTAssertTrue(force)
        }

        await store.send(.regenerateTitle(id: conversationID)) {
            $0.regeneratingTitleIds.insert(conversationID)
        }

        await store.receive(._titleGenerationFinished(id: conversationID)) {
            $0.regeneratingTitleIds.remove(conversationID)
        }

        XCTAssertEqual(captured.withValue { $0 }, [conversationID])
    }

    func testRegenerateTitleStaysBusyUntilGeneratorCompletes() async {
        let conversationID = UUID()
        let gate = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))

        let store = TestStore(initialState: ChatListFeature.State()) {
            ChatListFeature()
        }
        store.dependencies.conversationTitleGenerator = .init { _, _ in
            var iterator = gate.stream.makeAsyncIterator()
            _ = await iterator.next()
        }

        await store.send(.regenerateTitle(id: conversationID)) {
            $0.regeneratingTitleIds.insert(conversationID)
        }

        try? await Task.sleep(nanoseconds: 20_000_000)
        XCTAssertTrue(store.state.regeneratingTitleIds.contains(conversationID))

        gate.continuation.yield(())

        await store.receive(._titleGenerationFinished(id: conversationID)) {
            $0.regeneratingTitleIds.remove(conversationID)
        }
    }

    func testRegenerateTitleIgnoredWhileInFlight() async {
        let conversationID = UUID()
        let store = TestStore(
            initialState: ChatListFeature.State(regeneratingTitleIds: [conversationID])
        ) {
            ChatListFeature()
        }
        store.dependencies.conversationTitleGenerator = .init { _, _ in
            XCTFail("Should not be called while already regenerating")
        }

        await store.send(.regenerateTitle(id: conversationID))
    }

    func testRegenerateTitleIgnoredWhenAnotherConversationIsBusy() async {
        let busyConversation = UUID()
        let store = TestStore(
            initialState: ChatListFeature.State(regeneratingTitleIds: [busyConversation])
        ) {
            ChatListFeature()
        }
        store.dependencies.conversationTitleGenerator = .init { _, _ in
            XCTFail("Should not start when any conversation is busy")
        }

        await store.send(.regenerateTitle(id: UUID()))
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
