import ComposableArchitecture
import Dependencies
import XCTest
@testable import Valdis

@MainActor
final class ChatListFeatureTests: XCTestCase {
    func testServerBackedLoadImportsSnapshotsAndRequestsRemoteList() async {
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
        let provider = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .serverBacked,
            label: "Provider",
            baseURL: "https://example.com"
        )
        let sessionState = SessionState(
            capability: .llm,
            provider: provider,
            phase: .connected,
            failure: nil
        )
        let listContinuation = ContinuationBox<[ConversationSnapshot]>()
        let expectedRequestId = UUID(uuidString: "10000000-0000-0000-0000-000000000000")!
        let store = TestStore(initialState: ChatListFeature.State(sessionState: sessionState)) {
            ChatListFeature()
        }
        let imported = LockIsolated<[ConversationDTO]?>(nil)
        let capturedRequest = LockedValue<UUID?>(nil)

        store.dependencies.conversationCommands = .init(
            rename: { _, _ in },
            delete: { _ in },
            requestList: { requestId in
                capturedRequest.set(requestId)
            }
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

        await store.finish()

        let recorded = imported.withValue { $0 }
        XCTAssertEqual(recorded, snapshots.map(ConversationDTO.init))
        XCTAssertEqual(capturedRequest.get(), expectedRequestId)
    }

    func testServerBackedLoadFailureEmitsListError() async {
        struct TestError: Error {}

        let provider = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .serverBacked,
            label: "Provider",
            baseURL: "https://example.com"
        )
        let sessionState = SessionState(
            capability: .llm,
            provider: provider,
            phase: .connected,
            failure: nil
        )
        let listContinuation = ContinuationBox<[ConversationSnapshot]>()
        let expectedRequestId = UUID(uuidString: "20000000-0000-0000-0000-000000000000")!
        let store = TestStore(initialState: ChatListFeature.State(sessionState: sessionState)) {
            ChatListFeature()
        }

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

        await store.receive(._startListRequest(forceLoadingState: false)) { state in
            state.pendingRequestId = expectedRequestId
            state.hasLoadedConversationList = false
            state.status = .loading
        }

        XCTAssertEqual(store.state.pendingRequestId, expectedRequestId)

        await listContinuation.resume(throwing: TestError())

        let expectedError = ChatListFeature.ConversationListError(
            requestId: expectedRequestId,
            message: ChatListFeatureCopy.listLoadFailure,
            type: RealtimeEventType.conversationListRequest.rawValue
        )

        await store.receive(.listError(expectedError)) { state in
            state.pendingRequestId = nil
            state.hasLoadedConversationList = false
            state.status = .error(ChatListFeatureCopy.listLoadFailure)
        }
    }

    func testServerBackedDisconnectedSkipsListPipeline() async {
        let provider = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .serverBacked,
            label: "Provider",
            baseURL: "https://example.com"
        )
        let disconnectedState = SessionState(
            capability: .llm,
            provider: provider,
            phase: .failed,
            failure: nil
        )
        let store = TestStore(initialState: ChatListFeature.State(sessionState: disconnectedState)) {
            ChatListFeature()
        }
        store.dependencies.conversationCommands = .init(
            rename: { _, _ in },
            delete: { _ in },
            requestList: { _ in
                XCTFail("Should not request list when server-backed is disconnected")
            }
        )
        store.dependencies.conversations.listOrderedByActivity = {
            XCTFail("Should not query conversations when server-backed is disconnected")
            return []
        }

        await store.send(.onAppear)
        XCTAssertNil(store.state.pendingRequestId)
        XCTAssertFalse(store.state.hasLoadedConversationList)
        XCTAssertEqual(store.state.status, .idle)
    }

    func testLocalProviderSkipsListPipeline() async {
        let provider = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .http,
            label: "Local",
            baseURL: "http://localhost/v1",
            apiType: .completions
        )
        let sessionState = SessionState(
            capability: .llm,
            provider: provider,
            phase: .connected,
            failure: nil
        )

        let store = TestStore(initialState: ChatListFeature.State(sessionState: sessionState)) {
            ChatListFeature()
        }
        store.dependencies.conversationCommands = .init(
            rename: { _, _ in },
            delete: { _ in },
            requestList: { _ in
                XCTFail("Should not request list for local providers")
            }
        )
        store.dependencies.conversations.listOrderedByActivity = {
            XCTFail("Should not query list for local providers")
            return []
        }

        await store.send(.onAppear)
        XCTAssertNil(store.state.pendingRequestId)
        XCTAssertFalse(store.state.hasLoadedConversationList)
        XCTAssertEqual(store.state.status, .idle)
        XCTAssertFalse(store.state.isTransportBlocked)
        XCTAssertFalse(store.state.isManualTransportRetryInFlight)

        await store.finish()
    }

    func testLocalProviderIgnoresTransportDisconnect() async {
        let provider = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .http,
            label: "Local HTTP",
            baseURL: "http://localhost/v1",
            apiType: .responses
        )
        let sessionState = SessionState(
            capability: .llm,
            provider: provider,
            phase: .connected,
            failure: nil
        )

        let store = TestStore(initialState: ChatListFeature.State(sessionState: sessionState)) {
            ChatListFeature()
        }

        await store.send(.transportDisconnected)

        XCTAssertEqual(store.state.status, .idle)
        XCTAssertFalse(store.state.isTransportBlocked)
        XCTAssertFalse(store.state.isManualTransportRetryInFlight)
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
            provider: provider,
            phase: .connected,
            failure: nil
        )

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

        let expectedResponse = ChatListFeature.ConversationListResponse(
            requestId: expectedRequestId,
            conversations: []
        )

        await store.send(.listResponse(expectedResponse)) { state in
            state.pendingRequestId = nil
            state.hasLoadedConversationList = true
            state.status = .idle
        }

        await store.finish()

        XCTAssertEqual(capturedRequest.get(), expectedRequestId)
        let recorded = imported.withValue { $0 }
        XCTAssertEqual(recorded?.count, 0)
    }

    func testRemoteRequestFailureClearsPendingState() async {
        enum RequestError: Error { case failed }

        let expectedRequestId = UUID(uuidString: "40000000-0000-0000-0000-000000000000")!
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
            provider: provider,
            phase: .connected,
            failure: nil
        )

        let capturedRequest = LockedValue<UUID?>(nil)
        store.dependencies.conversationCommands = .init(
            rename: { _, _ in },
            delete: { _ in },
            requestList: { requestId in
                capturedRequest.set(requestId)
                throw RequestError.failed
            }
        )
        store.dependencies.conversations.listOrderedByActivity = { [] }
        store.dependencies.conversations.importConversations = { _ in }
        store.dependencies.uuid = IdGenerator { expectedRequestId }

        await store.send(.sessionConnectivityChanged(connectedState)) {
            $0.sessionState = connectedState
        }

        await store.receive(._startListRequest(forceLoadingState: true)) { state in
            state.pendingRequestId = expectedRequestId
            state.status = .loading
        }

        let expectedError = ChatListFeature.ConversationListError(
            requestId: expectedRequestId,
            message: ChatListFeatureCopy.listLoadFailure,
            type: RealtimeEventType.conversationListRequest.rawValue
        )

        await store.receive(.listError(expectedError)) { state in
            state.pendingRequestId = nil
            state.hasLoadedConversationList = false
            state.status = .error(ChatListFeatureCopy.listLoadFailure)
            state.isManualTransportRetryInFlight = false
        }

        XCTAssertEqual(capturedRequest.get(), expectedRequestId)
    }

    func testRenameConfirmedUpdatesLocalStorageBeforeCommand() async {
        let conversationID = UUID()
        let remoteExpectation = expectation(description: "remote rename called")
        let localExpectation = expectation(description: "local rename called")
        let remoteCapture = LockedValue<(UUID, String?)?>(nil)
        let localCapture = LockedValue<(UUID, String?)?>(nil)
        let order = LockIsolated<[String]>([])

        let store = TestStore(initialState: ChatListFeature.State()) {
            ChatListFeature()
        }

        store.dependencies.conversations.rename = { id, title in
            order.withValue { $0.append("local") }
            localCapture.set((id, title))
            localExpectation.fulfill()
            return nil
        }

        store.dependencies.conversationCommands = .init(
            rename: { id, title in
                order.withValue { $0.append("remote") }
                remoteCapture.set((id, title))
                remoteExpectation.fulfill()
            },
            delete: { _ in },
            requestList: { _ in }
        )

        await store.send(.renameConfirmed(id: conversationID, title: "  Hello  "))
        await fulfillment(of: [localExpectation, remoteExpectation], timeout: 0.1)
        await store.finish()

        let remoteRecorded = remoteCapture.get()
        XCTAssertEqual(remoteRecorded?.0, conversationID)
        XCTAssertEqual(remoteRecorded?.1, "Hello")

        let localRecorded = localCapture.get()
        XCTAssertEqual(localRecorded?.0, conversationID)
        XCTAssertEqual(localRecorded?.1, "Hello")

        XCTAssertEqual(order.withValue { $0 }, ["local", "remote"])
    }

    func testRenameConfirmedNormalizesEmptyStringsToNil() async {
        let conversationID = UUID()
        let remoteExpectation = expectation(description: "remote rename called")
        let localExpectation = expectation(description: "local rename called")
        let remoteCapture = LockedValue<(UUID, String?)?>(nil)
        let localCapture = LockedValue<(UUID, String?)?>(nil)

        let store = TestStore(initialState: ChatListFeature.State()) {
            ChatListFeature()
        }

        store.dependencies.conversations.rename = { id, title in
            localCapture.set((id, title))
            localExpectation.fulfill()
            return nil
        }

        store.dependencies.conversationCommands = .init(
            rename: { id, title in
                remoteCapture.set((id, title))
                remoteExpectation.fulfill()
            },
            delete: { _ in },
            requestList: { _ in }
        )

        await store.send(.renameConfirmed(id: conversationID, title: "   "))
        await fulfillment(of: [localExpectation, remoteExpectation], timeout: 0.1)
        await store.finish()

        let remoteRecorded = remoteCapture.get()
        XCTAssertEqual(remoteRecorded?.0, conversationID)
        XCTAssertNil(remoteRecorded?.1)

        let localRecorded = localCapture.get()
        XCTAssertEqual(localRecorded?.0, conversationID)
        XCTAssertNil(localRecorded?.1)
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

    func testRegenerateTitleUsesConversationCommands() async {
        let conversationID = UUID()
        let captured = LockIsolated<[UUID]>([])
        let provider = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .apple,
            label: "Provider",
            baseURL: ""
        )
        let connectedState = SessionState(
            capability: .llm,
            provider: provider,
            phase: .connected,
            failure: nil
        )

        let store = TestStore(
            initialState: ChatListFeature.State(sessionState: connectedState)
        ) {
            ChatListFeature()
        }
        store.dependencies.conversationCommands = .init(
            rename: { _, _ in },
            delete: { _ in },
            requestList: { _ in },
            regenerateTitle: { id, force in
                captured.withValue { $0.append(id) }
                XCTAssertTrue(force)
                return .started
            }
        )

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
        let provider = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .apple,
            label: "Provider",
            baseURL: ""
        )
        let connectedState = SessionState(
            capability: .llm,
            provider: provider,
            phase: .connected,
            failure: nil
        )
        let gate = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))

        let store = TestStore(
            initialState: ChatListFeature.State(sessionState: connectedState)
        ) {
            ChatListFeature()
        }
        store.dependencies.conversationCommands = .init(
            rename: { _, _ in },
            delete: { _ in },
            requestList: { _ in },
            regenerateTitle: { _, _ in
                var iterator = gate.stream.makeAsyncIterator()
                _ = await iterator.next()
                return .started
            }
        )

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
        store.dependencies.conversationCommands = .init(
            rename: { _, _ in },
            delete: { _ in },
            requestList: { _ in },
            regenerateTitle: { _, _ in
                XCTFail("Should not be called while already regenerating")
                return .inFlight
            }
        )

        await store.send(.regenerateTitle(id: conversationID))
    }

    func testRegenerateTitleIgnoredWhenAnotherConversationIsBusy() async {
        let busyConversation = UUID()
        let store = TestStore(
            initialState: ChatListFeature.State(regeneratingTitleIds: [busyConversation])
        ) {
            ChatListFeature()
        }
        store.dependencies.conversationCommands = .init(
            rename: { _, _ in },
            delete: { _ in },
            requestList: { _ in },
            regenerateTitle: { _, _ in
                XCTFail("Should not start when any conversation is busy")
                return .inFlight
            }
        )

        await store.send(.regenerateTitle(id: UUID()))
    }

    func testServerBackedRegenerateDoesNotTrackBusy() async {
        let conversationID = UUID()
        let invoked = expectation(description: "regenerateTitle called")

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

        let store = TestStore(initialState: ChatListFeature.State(sessionState: connectedState)) {
            ChatListFeature()
        }
        store.dependencies.conversationCommands = .init(
            rename: { _, _ in },
            delete: { _ in },
            requestList: { _ in },
            regenerateTitle: { id, force in
                XCTAssertEqual(id, conversationID)
                XCTAssertTrue(force)
                invoked.fulfill()
                return .started
            }
        )

        await store.send(.regenerateTitle(id: conversationID))
        XCTAssertTrue(store.state.regeneratingTitleIds.isEmpty)
        await fulfillment(of: [invoked], timeout: 0.1)
    }

    func testTitleRegenerationFailedAutoDismisses() async {
        let clock = TestClock()
        let message = "Title regeneration failed"
        let store = TestStore(initialState: ChatListFeature.State()) {
            ChatListFeature()
        } withDependencies: {
            $0.continuousClock = clock
        }

        await store.send(.titleRegenerationFailed(id: UUID(), message: message)) {
            $0.status = .error(message)
        }

        await clock.advance(by: .seconds(2))
        await store.receive(._clearErrorIfMatching(message: message)) {
            $0.status = .idle
        }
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
