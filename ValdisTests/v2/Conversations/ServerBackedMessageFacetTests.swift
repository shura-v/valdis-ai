import SwiftData
import Vapor
import XCTest
@testable import Valdis

final class ServerBackedMessageFacetTests: XCTestCase {
    func testStageCreatesTempAndDurableConversation() async throws {
        let storage = try Storage.makeInMemoryTestStorage()
        let storageClient = StorageClient.live(storage: storage)
        let conversationsClient = ConversationsClient.live(storageClient: storageClient)
        let recorder = ChatClientRecorder()
        let chatClient = recorder.makeClient()
        let facet = ServerBackedMessageFacet(
            conversations: conversationsClient,
            tempHistory: storageClient.tempHistory,
            chatClient: chatClient,
            eventEmitter: NoopEventEmitter(),
            dateProvider: .init(now: { Date(timeIntervalSince1970: 1_700_000_000) })
        )

        let conversationID = UUID()
        let messageID = UUID()
        let provider = makeServerBackedSnapshot()
        let createdAt = Date(timeIntervalSince1970: 1_700_000_000)

        let request = ServerBackedMessageStageRequest(
            provider: provider,
            conversationID: conversationID,
            messageID: messageID,
            text: "Hello",
            createdAt: createdAt,
            isNewConversation: true
        )

        try await facet.stage(request)

        let durable = try await storage.conversations.snapshot(conversationID)
        XCTAssertNotNil(durable)
        XCTAssertEqual(durable?.state, .sending)

        let tempConversations = try await storage.tempConversations.listOrderedByActivity()
        XCTAssertTrue(tempConversations.contains { $0.id == conversationID })

        let tempMessage = try await fetchTempMessage(id: messageID, storage: storage)
        XCTAssertEqual(tempMessage?.id, messageID)
        XCTAssertEqual(tempMessage?.text, "Hello")
        XCTAssertEqual(tempMessage?.isAcknowledged, false)
    }

    func testSubmitDispatchesThroughChatClient() async throws {
        let storage = try Storage.makeInMemoryTestStorage()
        let storageClient = StorageClient.live(storage: storage)
        let conversationsClient = ConversationsClient.live(storageClient: storageClient)
        let recorder = ChatClientRecorder()
        let chatClient = recorder.makeClient()
        let facet = ServerBackedMessageFacet(
            conversations: conversationsClient,
            tempHistory: storageClient.tempHistory,
            chatClient: chatClient,
            eventEmitter: NoopEventEmitter(),
            dateProvider: .init(now: { Date(timeIntervalSince1970: 1_700_000_000) })
        )

        let conversationID = UUID()
        let provider = makeServerBackedSnapshot()
        let createdAt = Date(timeIntervalSince1970: 1_700_000_100)

        try await facet.stage(
            ServerBackedMessageStageRequest(
                provider: provider,
                conversationID: conversationID,
                messageID: UUID(),
                text: "Hello",
                createdAt: createdAt,
                isNewConversation: true
            )
        )

        let messageID = UUID()
        let responseID = UUID()
        _ = try await facet.submit(
            ServerBackedMessageSubmitRequest(
                provider: provider,
                conversationID: conversationID,
                requestID: messageID,
                responseID: responseID,
                items: [.init(text: "Hello", id: messageID)],
                model: "gpt",
                params: nil
            )
        )

        let recorded = await recorder.recorded
        XCTAssertEqual(recorded.count, 1)
        XCTAssertEqual(recorded.first?.itemsEvent.conversation_id, conversationID)
        XCTAssertEqual(recorded.first?.itemsEvent.items.first?.id, messageID)
        XCTAssertEqual(recorded.first?.itemsEvent.request_id, messageID)
        XCTAssertEqual(recorded.first?.responseEvent.reply_to, messageID)
        XCTAssertEqual(recorded.first?.responseEvent.response_id, responseID)
        XCTAssertEqual(recorded.first?.responseEvent.model, "gpt")
        XCTAssertNil(recorded.first?.connectionID)

        let recordedProviders = await recorder.recordedProviders
        XCTAssertEqual(recordedProviders[conversationID]?.id, provider.id)

        let snapshot = try await storage.conversations.snapshot(conversationID)
        XCTAssertEqual(snapshot?.state, .streaming)
    }

    func testSubmitAnchorsResponseToNewestBufferedMessage() async throws {
        let storage = try Storage.makeInMemoryTestStorage()
        let storageClient = StorageClient.live(storage: storage)
        let conversationsClient = ConversationsClient.live(storageClient: storageClient)
        let recorder = ChatClientRecorder()
        let chatClient = recorder.makeClient()
        let facet = ServerBackedMessageFacet(
            conversations: conversationsClient,
            tempHistory: storageClient.tempHistory,
            chatClient: chatClient,
            eventEmitter: NoopEventEmitter(),
            dateProvider: .init(now: { Date(timeIntervalSince1970: 1_700_000_500) })
        )

        let conversationID = UUID()
        let provider = makeServerBackedSnapshot()
        let firstMessageID = UUID()
        let secondMessageID = UUID()
        let createdAt = Date(timeIntervalSince1970: 1_700_000_500)

        try await facet.stage(
            ServerBackedMessageStageRequest(
                provider: provider,
                conversationID: conversationID,
                messageID: firstMessageID,
                text: "First",
                createdAt: createdAt,
                isNewConversation: true
            )
        )

        try await facet.stage(
            ServerBackedMessageStageRequest(
                provider: provider,
                conversationID: conversationID,
                messageID: secondMessageID,
                text: "Second",
                createdAt: createdAt.addingTimeInterval(1),
                isNewConversation: false
            )
        )

        let requestID = UUID()
        let responseID = UUID()
        _ = try await facet.submit(
            ServerBackedMessageSubmitRequest(
                provider: provider,
                conversationID: conversationID,
                requestID: requestID,
                responseID: responseID,
                items: [
                    .init(text: "First", id: firstMessageID),
                    .init(text: "Second", id: secondMessageID)
                ],
                model: "gpt",
                params: nil
            )
        )

        let recorded = await recorder.recorded
        XCTAssertEqual(recorded.count, 1)
        XCTAssertEqual(recorded.first?.responseEvent.reply_to, secondMessageID)
        XCTAssertEqual(recorded.first?.itemsEvent.items.map(\.id), [firstMessageID, secondMessageID])
    }

    func testSubmitReacquiresSessionAfterReconnect() async throws {
        let storage = try Storage.makeInMemoryTestStorage()
        let storageClient = StorageClient.live(storage: storage)
        let conversationsClient = ConversationsClient.live(storageClient: storageClient)
        let provider = makeServerBackedSnapshot()

        let firstSession = makeSessionState(provider: provider, connectionId: UUID())
        let secondSession = makeSessionState(provider: provider, connectionId: UUID())
        let leaseQueue = SessionLeaseQueue(states: [firstSession, secondSession])
        let contextRecorder = SessionContextRecorder()

        let chatClient = ChatClient(
            setConversationContext: { conversationID, provider, session in
                await contextRecorder.record(
                    conversationID: conversationID,
                    provider: provider,
                    session: session
                )
            },
            submit: { itemsEvent, responseEvent, _ in
                _ = itemsEvent
                _ = responseEvent
                return Task {
                    .cancelled(
                        ConversationResponseCancelledEvent(
                            conversationID: responseEvent.conversation_id,
                            responseID: responseEvent.response_id,
                            updatedAt: Date()
                        )
                    )
                }
            },
            cancelActive: { _ in },
            requiresConnection: { _ in false },
            reset: {}
        )

        let inferenceSessions = InferenceSessionsClient(
            current: { _ in nil },
            observeStream: { _, _ in AsyncStream { $0.finish() } },
            withSession: { capability, _, body in
                guard capability == .llm else { return }
                let lease = try await leaseQueue.nextLease()
                try await body(lease)
            },
            runInference: { command in
                .cancelled(
                    ConversationResponseCancelledEvent(
                        conversationID: command.request.conversationID,
                        responseID: command.request.responseID,
                        updatedAt: Date()
                    )
                )
            },
            cancelInference: { _ in },
            addBeforeDisconnectHook: { _, _, _ in nil },
            removeBeforeDisconnectHook: { _ in }
        )

        let facet = ServerBackedMessageFacet(
            conversations: conversationsClient,
            tempHistory: storageClient.tempHistory,
            chatClient: chatClient,
            eventEmitter: NoopEventEmitter(),
            dateProvider: .init(now: { Date(timeIntervalSince1970: 1_700_001_200) }),
            inferenceSessions: inferenceSessions
        )

        let conversationID = UUID()
        let createdAt = Date(timeIntervalSince1970: 1_700_001_300)
        let stagedMessageID = UUID()

        try await facet.stage(
            ServerBackedMessageStageRequest(
                provider: provider,
                conversationID: conversationID,
                messageID: stagedMessageID,
                text: "Hello",
                createdAt: createdAt,
                isNewConversation: true
            )
        )

        let stagedSessions = await contextRecorder.sessions(for: conversationID)
        XCTAssertEqual(stagedSessions.count, 1)
        XCTAssertEqual(stagedSessions.first??.connectionId, firstSession.connectionId)

        let requestID = UUID()
        let responseID = UUID()
        _ = try await facet.submit(
            ServerBackedMessageSubmitRequest(
                provider: provider,
                conversationID: conversationID,
                requestID: requestID,
                responseID: responseID,
                items: [.init(text: "Hi again", id: requestID)],
                model: "gpt",
                params: nil
            )
        )

        let recordedSessions = await contextRecorder.sessions(for: conversationID)
        XCTAssertEqual(recordedSessions.count, 2)
        XCTAssertEqual(recordedSessions.last??.connectionId, secondSession.connectionId)
    }

    func testHandleMessageCreatedPromotesRecords() async throws {
        let storage = try Storage.makeInMemoryTestStorage()
        let storageClient = StorageClient.live(storage: storage)
        let conversationsClient = ConversationsClient.live(storageClient: storageClient)
        let recorder = ChatClientRecorder()
        let chatClient = recorder.makeClient()
        let facet = ServerBackedMessageFacet(
            conversations: conversationsClient,
            tempHistory: storageClient.tempHistory,
            chatClient: chatClient,
            eventEmitter: NoopEventEmitter(),
            dateProvider: .init(now: { Date(timeIntervalSince1970: 1_700_000_000) })
        )

        let conversationID = UUID()
        try await storage.conversations.create(
            id: conversationID,
            createdAt: Date(),
            state: .sending
        )

        let event = ConversationItemAddedEvent(
            conversationID: conversationID,
            messageID: UUID(),
            seq: 1,
            role: .assistant,
            text: "Hi there",
            createdAt: Date(timeIntervalSince1970: 1_700_000_200),
            updatedAt: Date(timeIntervalSince1970: 1_700_000_200),
            isDeleted: false
        )

        await facet.handleMessageCreated(event)

        let durableMessage = try await storage.messages.getSnapshot(event.messageID)
        XCTAssertEqual(durableMessage?.text, "Hi there")
        XCTAssertEqual(durableMessage?.role, .assistant)

        let tempExists = try await fetchTempMessage(id: event.messageID, storage: storage)
        XCTAssertNil(tempExists)

        let activity = try await storage.conversations.snapshot(conversationID)
        XCTAssertEqual(activity?.lastActivityAt, event.updatedAt)
    }

    func testCancellationKeepsSendingStateWhileMessagesPending() async throws {
        let storage = try Storage.makeInMemoryTestStorage()
        let storageClient = StorageClient.live(storage: storage)
        let conversationsClient = ConversationsClient.live(storageClient: storageClient)
        let provider = makeServerBackedSnapshot()

        let chatClient = ChatClient(
            setConversationContext: { _, _, _ in },
            submit: { _, _, _ in throw CancellationError() },
            cancelActive: { _ in },
            requiresConnection: { _ in false },
            reset: {}
        )

        let facet = ServerBackedMessageFacet(
            conversations: conversationsClient,
            tempHistory: storageClient.tempHistory,
            chatClient: chatClient,
            eventEmitter: NoopEventEmitter(),
            dateProvider: .init(now: { Date(timeIntervalSince1970: 1_700_000_300) })
        )

        let conversationID = UUID()
        let messageID = UUID()
        let createdAt = Date(timeIntervalSince1970: 1_700_000_300)

        try await facet.stage(
            ServerBackedMessageStageRequest(
                provider: provider,
                conversationID: conversationID,
                messageID: messageID,
                text: "Hello",
                createdAt: createdAt,
                isNewConversation: true
            )
        )

        do {
            _ = try await facet.submit(
                ServerBackedMessageSubmitRequest(
                    provider: provider,
                    conversationID: conversationID,
                    requestID: UUID(),
                    responseID: UUID(),
                    items: [.init(text: "Hello", id: messageID)],
                    model: "gpt",
                    params: nil
                )
            )
            XCTFail("Expected cancellation")
        } catch is CancellationError {
            // expected
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        let snapshot = try await storage.conversations.snapshot(conversationID)
        XCTAssertEqual(snapshot?.state, .sending)
    }
}

private func fetchTempMessage(id: UUID, storage: Valdis.Storage) async throws -> TempMessageSnapshot? {
    let context = ModelContext(storage.modelContainer)
    let fetch = FetchDescriptor<TempMessage>(predicate: #Predicate { $0.id == id })
    return try context.fetch(fetch).first?.toSnapshot()
}

private func makeServerBackedSnapshot(
    id: UUID = UUID(),
    label: String = "Server Provider",
    baseURL: String = "https://example.com"
) -> ProviderSnapshot {
    ProviderSnapshot(
        id: id,
        capability: .llm,
        kind: .serverBacked,
        label: label,
        baseURL: baseURL,
        authKind: .none,
        keychainRef: "",
        updatedAt: .init(timeIntervalSince1970: 1_700_000_000)
    )
}

private func makeSessionState(
    provider: ProviderSnapshot,
    connectionId: UUID = UUID()
) -> SessionState {
    SessionState(
        capability: .llm,
        connectionId: connectionId,
        provider: provider,
        phase: .connected,
        lastTransitionAt: Date(timeIntervalSince1970: 1_700_000_000),
        failure: nil
    )
}

private func makeTestLlmSession(for state: SessionState) -> LlmSession {
    let provider = state.provider ?? makeServerBackedSnapshot()
    return LlmSession(
        snapshot: provider,
        capability: TestServerFacetLlmCapability(),
        policy: SessionPolicy()
    )
}

private actor SessionLeaseQueue {
    private var states: [SessionState]

    init(states: [SessionState]) {
        self.states = states
    }

    func nextLease() throws -> SessionLease<LlmSession> {
        guard states.isEmpty == false else {
            throw InferenceSessionsError.sessionUnavailable(.llm)
        }

        let state = states.removeFirst()
        return SessionLease(
            session: makeTestLlmSession(for: state),
            state: state,
            token: SessionLeaseToken(capability: .llm, connectionId: state.connectionId)
        )
    }
}

private actor SessionContextRecorder {
    private var sessions: [UUID: [SessionState?]] = [:]

    func record(
        conversationID: UUID,
        provider: ProviderSnapshot,
        session: SessionState?
    ) {
        _ = provider
        sessions[conversationID, default: []].append(session)
    }

    func sessions(for conversationID: UUID) -> [SessionState?] {
        sessions[conversationID] ?? []
    }
}

private struct TestServerFacetLlmCapability: LlmCapability {
    var modelProvisioning: ModelProvisioning? { nil }
    var conversationsFacet: LlmConversationsFacet? { nil }

    func listModels(_ request: LlmModelListRequest) async throws -> [String] {
        _ = request
        return []
    }

    func createResponse(_ request: LlmInferenceRequest) async throws -> LlmResponseResult {
        _ = request
        throw CancellationError()
    }

    func cancelResponse(_ cancellation: LlmResponseCancellation) async throws {
        _ = cancellation
    }
}

private struct NoopEventEmitter: RealtimeEventEmitting {
    func sendMessageIgnored(id: UUID, connectionId: UUID) async {}

    func sendMessageCreated(
        _ dto: MessageDTO,
        conversationId: UUID,
        initiating: UUID?
    ) async throws {}

    func sendMessageUpdated(
        _ dto: MessageDTO,
        conversationId: UUID,
        initiating: UUID?
    ) async throws {}

    func sendConversationStateChanged(
        _ dto: ConversationDTO,
        excluding: UUID?
    ) async {}

    func broadcastToAllConnections(
        _ event: any RealtimeEvent,
        excluding: UUID?
    ) async {}

    func sendError(
        msg: String,
        ws: WebSocket?,
        connectionId: UUID?,
        details: [String : String]
    ) async {}
}

private actor ChatClientRecorder {
    struct Submission {
        var itemsEvent: ConversationItemsCreateEvent
        var responseEvent: ConversationResponseCreateEvent
        var connectionID: UUID?
    }

    private var submissions: [Submission] = []
    private var providers: [UUID: ProviderSnapshot] = [:]

    nonisolated func makeClient() -> ChatClient {
        let recorder = self
        return ChatClient(
            setConversationContext: { conversationID, provider, _ in
                await recorder.store(provider: provider, for: conversationID)
            },
            submit: { itemsEvent, responseEvent, connectionID in
                await recorder.record(
                    itemsEvent: itemsEvent,
                    responseEvent: responseEvent,
                    connectionID: connectionID
                )
                return Task {
                    .cancelled(
                        ConversationResponseCancelledEvent(
                            conversationID: responseEvent.conversation_id,
                            responseID: responseEvent.response_id,
                            updatedAt: Date()
                        )
                    )
                }
            },
            cancelActive: { _ in },
            requiresConnection: { _ in false },
            reset: {}
        )
    }

    func store(provider: ProviderSnapshot, for conversationID: UUID) {
        providers[conversationID] = provider
    }

    func record(
        itemsEvent: ConversationItemsCreateEvent,
        responseEvent: ConversationResponseCreateEvent,
        connectionID: UUID?
    ) {
        submissions.append(
            Submission(
                itemsEvent: itemsEvent,
                responseEvent: responseEvent,
                connectionID: connectionID
            )
        )
    }

    var recorded: [Submission] {
        get async { submissions }
    }

    var recordedProviders: [UUID: ProviderSnapshot] {
        get async { providers }
    }
}
