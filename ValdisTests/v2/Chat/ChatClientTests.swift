@testable import Valdis
import Foundation
import Vapor
import XCTest

final class ChatClientTests: XCTestCase {
    func testSubmitCancelsActiveInferenceBeforeStartingNext() async throws {
        let descriptor = ProviderDescriptor(
            id: UUID(),
            kind: .serverBacked,
            baseURL: "https://example.com"
        )
        let environment = makeChatClientEnvironment(descriptor: descriptor)
        let client = environment.client
        let capability = environment.capability
        let snapshot = environment.snapshot
        let sessionState = environment.sessionState

        let conversationID = UUID()
        await client.setConversationContext(conversationID, snapshot, sessionState)

        let firstMessage = ConversationItemsCreateEvent.Item(text: "Hello", id: UUID())
        let firstEvent = ConversationItemsCreateEvent(
            request_id: firstMessage.id,
            conversation_id: conversationID,
            items: [firstMessage]
        )
        let firstResponse = ConversationResponseCreateEvent(
            request_id: firstMessage.id,
            conversation_id: conversationID,
            reply_to: firstMessage.id,
            response_id: UUID(uuidString: "00000000-0000-0000-0000-0000000000AA")!,
            model: "model-a",
            params: nil
        )

        try await client.submit(firstEvent, firstResponse, nil)

        let firstRequests = await capability.inferenceRequests
        XCTAssertEqual(firstRequests.count, 1)
        XCTAssertEqual(firstRequests.first?.prompt, "Hello")
        XCTAssertEqual(firstRequests.first?.requestID, firstMessage.id)
        XCTAssertEqual(firstRequests.first?.replyToMessageID, firstMessage.id)
        XCTAssertEqual(firstRequests.first?.responseID, firstResponse.response_id)

        let secondMessage = ConversationItemsCreateEvent.Item(text: "Second", id: UUID())
        let secondEvent = ConversationItemsCreateEvent(
            request_id: secondMessage.id,
            conversation_id: conversationID,
            items: [secondMessage]
        )
        let secondResponse = ConversationResponseCreateEvent(
            request_id: secondMessage.id,
            conversation_id: conversationID,
            reply_to: secondMessage.id,
            response_id: UUID(uuidString: "00000000-0000-0000-0000-0000000000BB")!,
            model: "model-b",
            params: nil
        )

        let submitTask = Task<Void, Error> {
            try await client.submit(secondEvent, secondResponse, nil)
        }

        let cancellation = try await capability.awaitCancellation()
        XCTAssertEqual(cancellation.conversationID, conversationID)

        await capability.send(
            .responseCancelled(
                ConversationResponseCancelledEvent(
                    conversationID: conversationID,
                    responseID: cancellation.responseID,
                    updatedAt: Date()
                )
            )
        )

        try await submitTask.value

        let allRequests = await capability.inferenceRequests
        XCTAssertEqual(allRequests.count, 2)
        XCTAssertEqual(allRequests.last?.prompt, "Second")
        XCTAssertEqual(allRequests.last?.requestID, secondMessage.id)
        XCTAssertEqual(allRequests.last?.replyToMessageID, secondMessage.id)
        XCTAssertEqual(allRequests.last?.responseID, secondResponse.response_id)
    }

    func testSubmitDoesNotHangWhenPreviousResponseAlreadyCompleted() async throws {
        let descriptor = ProviderDescriptor(
            id: UUID(),
            kind: .serverBacked,
            baseURL: "https://example.com"
        )
        let environment = makeChatClientEnvironment(descriptor: descriptor)
        let client = environment.client
        let capability = environment.capability
        let snapshot = environment.snapshot
        let sessionState = environment.sessionState

        let conversationID = UUID()
        await client.setConversationContext(conversationID, snapshot, sessionState)

        let firstMessage = ConversationItemsCreateEvent.Item(text: "Hello", id: UUID())
        let firstEvent = ConversationItemsCreateEvent(
            request_id: firstMessage.id,
            conversation_id: conversationID,
            items: [firstMessage]
        )
        let firstResponse = ConversationResponseCreateEvent(
            request_id: firstMessage.id,
            conversation_id: conversationID,
            reply_to: firstMessage.id,
            response_id: UUID(uuidString: "00000000-0000-0000-0000-0000000000AA")!,
            model: "model-a",
            params: nil
        )

        try await client.submit(firstEvent, firstResponse, nil)

        let firstRequests = await capability.inferenceRequests
        let firstResponseID = try XCTUnwrap(firstRequests.first?.responseID)

        await capability.send(
            .responseCompleted(
                ConversationResponseCompletedEvent(
                    conversationID: conversationID,
                    responseID: firstResponseID,
                    updatedAt: Date()
                )
            )
        )

        let secondMessage = ConversationItemsCreateEvent.Item(text: "Second", id: UUID())
        let secondEvent = ConversationItemsCreateEvent(
            request_id: secondMessage.id,
            conversation_id: conversationID,
            items: [secondMessage]
        )
        let secondResponse = ConversationResponseCreateEvent(
            request_id: secondMessage.id,
            conversation_id: conversationID,
            reply_to: secondMessage.id,
            response_id: UUID(uuidString: "00000000-0000-0000-0000-0000000000BB")!,
            model: "model-b",
            params: nil
        )

        let submitTask = Task<Void, Error> {
            try await client.submit(secondEvent, secondResponse, nil)
        }

        try await Task.sleep(nanoseconds: 60_000_000)

        await client.registerTerminalEvent(
            .responseCompleted(
                ConversationResponseCompletedEvent(
                    conversationID: conversationID,
                    responseID: firstResponseID,
                    updatedAt: Date()
                )
            )
        )

        try await submitTask.value

        let allRequests = await capability.inferenceRequests
        XCTAssertEqual(allRequests.count, 2)
        XCTAssertEqual(allRequests.last?.prompt, "Second")
        XCTAssertEqual(allRequests.last?.requestID, secondMessage.id)
        XCTAssertEqual(allRequests.last?.replyToMessageID, secondMessage.id)
        XCTAssertEqual(allRequests.last?.responseID, secondResponse.response_id)
    }

    func testRepeatedSubmitDoesNotDuplicateCancellation() async throws {
        let descriptor = ProviderDescriptor(
            id: UUID(),
            kind: .serverBacked,
            baseURL: "https://example.com"
        )
        let environment = makeChatClientEnvironment(descriptor: descriptor)
        let client = environment.client
        let capability = environment.capability
        let snapshot = environment.snapshot
        let sessionState = environment.sessionState

        let conversationID = UUID()
        await client.setConversationContext(conversationID, snapshot, sessionState)

        let firstMessage = ConversationItemsCreateEvent.Item(text: "Hello", id: UUID())
        let firstEvent = ConversationItemsCreateEvent(
            request_id: firstMessage.id,
            conversation_id: conversationID,
            items: [firstMessage]
        )
        let firstResponse = ConversationResponseCreateEvent(
            request_id: firstMessage.id,
            conversation_id: conversationID,
            reply_to: firstMessage.id,
            response_id: UUID(uuidString: "00000000-0000-0000-0000-00000000C0DE")!,
            model: "model-a",
            params: nil
        )

        try await client.submit(firstEvent, firstResponse, nil)

        await capability.holdNextCreateResponse()

        let secondMessage = ConversationItemsCreateEvent.Item(text: "Second", id: UUID())
        let secondEvent = ConversationItemsCreateEvent(
            request_id: secondMessage.id,
            conversation_id: conversationID,
            items: [secondMessage]
        )
        let secondResponse = ConversationResponseCreateEvent(
            request_id: secondMessage.id,
            conversation_id: conversationID,
            reply_to: secondMessage.id,
            response_id: UUID(uuidString: "00000000-0000-0000-0000-00000000BEEF")!,
            model: "model-b",
            params: nil
        )

        let secondSubmit = Task<Void, Error> {
            try await client.submit(secondEvent, secondResponse, nil)
        }

        let firstCancellation = try await capability.awaitCancellation()

        let thirdMessage = ConversationItemsCreateEvent.Item(text: "Third", id: UUID())
        let thirdEvent = ConversationItemsCreateEvent(
            request_id: thirdMessage.id,
            conversation_id: conversationID,
            items: [thirdMessage]
        )
        let thirdResponse = ConversationResponseCreateEvent(
            request_id: thirdMessage.id,
            conversation_id: conversationID,
            reply_to: thirdMessage.id,
            response_id: UUID(uuidString: "00000000-0000-0000-0000-00000000CAFE")!,
            model: "model-c",
            params: nil
        )

        let thirdSubmit = Task<Void, Error> {
            try await client.submit(thirdEvent, thirdResponse, nil)
        }

        await Task.yield()

        await capability.resumeCreateResponse()

        await capability.send(
            .responseCancelled(
                ConversationResponseCancelledEvent(
                    conversationID: firstCancellation.conversationID,
                    responseID: firstCancellation.responseID,
                    updatedAt: Date()
                )
            )
        )

        try await secondSubmit.value
        try await thirdSubmit.value

        let cancellations = await capability.cancellationLog
        XCTAssertEqual(cancellations.count, 1)
        XCTAssertEqual(cancellations.first?.responseID, firstResponse.response_id)

        let inferenceRequests = await capability.inferenceRequests
        XCTAssertEqual(inferenceRequests.count, 3)
        XCTAssertEqual(inferenceRequests.last?.requestID, thirdMessage.id)
    }

    func testServerBackedFacetSubmitsViaLiveChatClient() async throws {
        let descriptor = ProviderDescriptor(
            id: UUID(),
            kind: .serverBacked,
            baseURL: "https://example.com"
        )
        let environment = makeChatClientEnvironment(descriptor: descriptor)
        let client = environment.client
        let capability = environment.capability
        let snapshot = environment.snapshot
        let sessionState = environment.sessionState

        let storage = try Valdis.Storage.makeInMemoryTestStorage()
        let storageClient = StorageClient.live(storage: storage)
        let conversationsClient = ConversationsClient.live(storageClient: storageClient)

        let facet = ServerBackedMessageFacet(
            conversations: conversationsClient,
            tempHistory: storageClient.tempHistory,
            chatClient: client,
            eventEmitter: NoopServerEventEmitter(),
            dateProvider: DateProvider(now: { Date(timeIntervalSince1970: 1_700_010_000) })
        )

        let conversationID = UUID()
        let firstMessageID = UUID()
        let secondMessageID = UUID()
        let createdAt = Date(timeIntervalSince1970: 1_700_010_000)

        try await facet.stage(
            ServerBackedMessageStageRequest(
                provider: snapshot,
                conversationID: conversationID,
                messageID: firstMessageID,
                text: "First",
                createdAt: createdAt,
                isNewConversation: true
            )
        )

        try await facet.stage(
            ServerBackedMessageStageRequest(
                provider: snapshot,
                conversationID: conversationID,
                messageID: secondMessageID,
                text: "Second",
                createdAt: createdAt.addingTimeInterval(1),
                isNewConversation: false
            )
        )

        await client.setConversationContext(conversationID, snapshot, sessionState)

        let requestID = UUID()
        let responseID = UUID()
        let submitResult = try await facet.submit(
            ServerBackedMessageSubmitRequest(
                provider: snapshot,
                conversationID: conversationID,
                requestID: requestID,
                responseID: responseID,
                items: [
                    .init(text: "First", id: firstMessageID),
                    .init(text: "Second", id: secondMessageID)
                ],
                model: "gpt-server",
                params: LLMParams(maxContextMessages: 4)
            )
        )

        XCTAssertEqual(submitResult.messageIDs, [firstMessageID, secondMessageID])

        let inferenceRequests = await capability.inferenceRequests
        XCTAssertEqual(inferenceRequests.count, 1)
        let recordedRequest = try XCTUnwrap(inferenceRequests.first)
        XCTAssertEqual(recordedRequest.requestID, requestID)
        XCTAssertEqual(recordedRequest.responseID, responseID)
        XCTAssertEqual(recordedRequest.replyToMessageID, secondMessageID)
        XCTAssertEqual(recordedRequest.modelID, "gpt-server")
        XCTAssertEqual(recordedRequest.items.map(\.id), [firstMessageID, secondMessageID])
        XCTAssertEqual(recordedRequest.prompt, "First\n\nSecond")

        let conversationSnapshot = try await storage.conversations.snapshot(conversationID)
        XCTAssertEqual(conversationSnapshot?.state, .streaming)
    }
}

private func makeChatClientEnvironment(
    descriptor: ProviderDescriptor,
    policy: SessionPolicy = SessionPolicy(eventBufferLimit: 4)
) -> (
    client: ChatClient,
    capability: TestCapability,
    snapshot: ProviderSnapshot,
    sessionState: SessionState,
    capabilitySessions: CapabilitySessionsClient,
    session: LlmSession
) {
    let capability = TestCapability()
    let session = LlmSession(
        descriptor: descriptor,
        capability: capability,
        policy: policy
    )
    let snapshot = ProviderSnapshot(
        id: descriptor.id,
        capability: .llm,
        kind: descriptor.kind,
        label: "Server Provider",
        baseURL: descriptor.baseURL,
        authKind: descriptor.authKind,
        keychainRef: descriptor.keychainRef,
        updatedAt: Date(timeIntervalSince1970: 1_700_000_000)
    )
    let sessionState = SessionState(
        capability: .llm,
        connectionId: UUID(),
        provider: snapshot,
        phase: .connected,
        lastTransitionAt: Date(),
        failure: nil
    )

    let capabilitySessions = CapabilitySessionsClient(
        current: { capability in
            capability == .llm ? sessionState : nil
        },
        observeStream: { capability, _ in
            guard capability == .llm else {
                return AsyncStream { continuation in continuation.finish() }
            }
            return AsyncStream { continuation in
                continuation.yield(sessionState)
                continuation.finish()
            }
        },
        withLlmSession: { _, body in
            await body(session)
        },
        withSttSession: { _, _ in },
        withTtsSession: { _, _ in },
        withHistorySession: { _, _ in },
        addBeforeDisconnectHook: { _, _ in nil },
        removeBeforeDisconnectHook: { _ in }
    )

    let client = ChatClient.live(
        capabilitySessions: capabilitySessions,
        inferenceSessions: .noop
    )

    return (client, capability, snapshot, sessionState, capabilitySessions, session)
}

private struct NoopServerEventEmitter: RealtimeEventEmitting {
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

private final class TestCapability: LlmCapability, @unchecked Sendable {
    nonisolated var modelProvisioning: ModelProvisioning? { nil }
    nonisolated var conversationsFacet: LlmConversationsFacet? { nil }

    private let state = State()

    func listModels(_ request: LlmModelListRequest) async throws {
        _ = request
    }

    func createResponse(_ request: LlmInferenceRequest) async throws {
        await state.awaitCreateResponsePermission()
        await state.recordInferenceRequest(request)
    }

    func cancelResponse(_ cancellation: LlmResponseCancellation) async throws {
        await state.recordCancellation(cancellation)
    }

    func events() -> AsyncStream<LlmSessionEvent> {
        AsyncStream { continuation in
            let identifier = UUID()

            Task<Void, Never> {
                await state.storeContinuation(continuation, id: identifier)
            }

            continuation.onTermination = { [state] _ in
                Task<Void, Never> {
                    await state.removeContinuation(id: identifier)
                }
            }
        }
    }

    func awaitCancellation() async throws -> LlmResponseCancellation {
        try await state.nextCancellation()
    }

    var inferenceRequests: [LlmInferenceRequest] {
        get async {
            await state.inferenceRequestsSnapshot()
        }
    }

    var cancellationLog: [LlmResponseCancellation] {
        get async {
            await state.cancellationLogSnapshot()
        }
    }

    func holdNextCreateResponse() async {
        await state.beginHoldingCreateResponse()
    }

    func resumeCreateResponse() async {
        await state.resumeCreateResponse()
    }

    func send(_ event: LlmSessionEvent) async {
        await state.yield(event)
        await Task.yield()
    }
}

private actor State {
    typealias CancellationContinuation = CheckedContinuation<LlmResponseCancellation, Error>

    private var inferenceRequests: [LlmInferenceRequest] = []
    private var cancellations: [LlmResponseCancellation] = []
    private var cancellationLog: [LlmResponseCancellation] = []
    private var cancellationWaiters: [(UUID, CancellationContinuation)] = []
    private var continuations: [UUID: AsyncStream<LlmSessionEvent>.Continuation] = [:]
    private var holdNextCreateResponse = false
    private var createResponseContinuation: CheckedContinuation<Void, Never>?

    func recordInferenceRequest(_ request: LlmInferenceRequest) {
        inferenceRequests.append(request)
    }

    func recordCancellation(_ cancellation: LlmResponseCancellation) {
        cancellationLog.append(cancellation)
        if cancellationWaiters.isEmpty == false {
            let (_, continuation) = cancellationWaiters.removeFirst()
            continuation.resume(returning: cancellation)
        } else {
            cancellations.append(cancellation)
        }
    }

    func storeContinuation(
        _ continuation: AsyncStream<LlmSessionEvent>.Continuation,
        id: UUID
    ) {
        continuations[id] = continuation
    }

    func removeContinuation(id: UUID) {
        continuations.removeValue(forKey: id)
    }

    func inferenceRequestsSnapshot() -> [LlmInferenceRequest] {
        inferenceRequests
    }

    func nextCancellation() async throws -> LlmResponseCancellation {
        if cancellations.isEmpty == false {
            return cancellations.removeFirst()
        }

        let identifier = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                cancellationWaiters.append((identifier, continuation))
            }
        } onCancel: { [self] in
            _ = Task.detached(priority: nil) { @Sendable () async -> Void in
                await self.cancelWaiter(id: identifier)
            }
        }
    }

    func yield(_ event: LlmSessionEvent) {
        for continuation in continuations.values {
            continuation.yield(event)
        }
    }

    private func cancelWaiter(id: UUID) {
        guard let index = cancellationWaiters.firstIndex(where: { $0.0 == id }) else {
            return
        }

        let (_, continuation) = cancellationWaiters.remove(at: index)
        continuation.resume(throwing: CancellationError())
    }

    func cancellationLogSnapshot() -> [LlmResponseCancellation] {
        cancellationLog
    }

    func beginHoldingCreateResponse() {
        holdNextCreateResponse = true
    }

    func awaitCreateResponsePermission() async {
        guard holdNextCreateResponse else { return }
        holdNextCreateResponse = false
        await withCheckedContinuation { continuation in
            createResponseContinuation = continuation
        }
    }

    func resumeCreateResponse() {
        createResponseContinuation?.resume()
        createResponseContinuation = nil
    }
}
