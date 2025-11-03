@testable import Valdis
import Foundation
import Vapor
import XCTest

final class ChatClientTests: XCTestCase {
    func testSubmitCancelsActiveInferenceBeforeStartingNext() async throws {
        let capability = TestCapability()
        let registry = LegacySessionRegistry()
        let factory = LlmCapabilityFactory { _ in capability }
        let policy = SessionPolicy(eventBufferLimit: 4)
        let uuidSequence = LockedValue<[UUID]>([
            UUID(uuidString: "00000000-0000-0000-0000-0000000000AA")!,
            UUID(uuidString: "00000000-0000-0000-0000-0000000000BB")!,
            UUID(uuidString: "00000000-0000-0000-0000-0000000000CC")!
        ])
        let generator = IdGenerator {
            uuidSequence.withValue { storage in
                guard storage.isEmpty == false else { return UUID() }
                return storage.removeFirst()
            }
        }

        let client = ChatClient.live(
            registry: registry,
            capabilityFactory: factory,
            policy: policy,
            uuid: generator
        )

        let descriptor = ProviderDescriptor(
            id: UUID(),
            kind: .serverBacked,
            baseURL: "https://example.com",
        )

        let conversationID = UUID()
        await client.setConversationDescriptor(descriptor, conversationID)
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

        let cancelledResponseID = cancellation.responseID
        await capability.send(
            .responseCancelled(
                ConversationResponseCancelledEvent(
                    conversationID: conversationID,
                    responseID: cancelledResponseID,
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
        let capability = TestCapability()
        let registry = LegacySessionRegistry()
        let factory = LlmCapabilityFactory { _ in capability }
        let policy = SessionPolicy(
            eventBufferLimit: 4,
            requestTimeout: .milliseconds(50)
        )
        let uuidSequence = LockedValue<[UUID]>([
            UUID(uuidString: "00000000-0000-0000-0000-0000000000AA")!,
            UUID(uuidString: "00000000-0000-0000-0000-0000000000BB")!,
            UUID(uuidString: "00000000-0000-0000-0000-0000000000CC")!,
            UUID(uuidString: "00000000-0000-0000-0000-0000000000DD")!
        ])
        let generator = IdGenerator {
            uuidSequence.withValue { storage in
                guard storage.isEmpty == false else { return UUID() }
                return storage.removeFirst()
            }
        }

        let client = ChatClient.live(
            registry: registry,
            capabilityFactory: factory,
            policy: policy,
            uuid: generator
        )

        let descriptor = ProviderDescriptor(
            id: UUID(),
            kind: .serverBacked,
            baseURL: "https://example.com",
        )

        let conversationID = UUID()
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

        await client.setConversationDescriptor(descriptor, conversationID)
        try await client.submit(firstEvent, firstResponse, nil)

        let firstRequests = await capability.inferenceRequests
        let firstResponseID = try XCTUnwrap(firstRequests.first?.responseID)
        XCTAssertEqual(firstRequests.first?.requestID, firstMessage.id)
        XCTAssertEqual(firstRequests.first?.replyToMessageID, firstMessage.id)
        XCTAssertEqual(firstResponseID, firstResponse.response_id)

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

    func testServerBackedFacetSubmitsViaLiveChatClient() async throws {
        let storage = try Valdis.Storage.makeInMemoryTestStorage()
        let storageClient = StorageClient.live(storage: storage)
        let conversationsClient = ConversationsClient.live(storageClient: storageClient)

        let capability = TestCapability()
        let registry = LegacySessionRegistry()
        let factory = LlmCapabilityFactory { _ in capability }
        let policy = SessionPolicy(eventBufferLimit: 4)
        let chatClient = ChatClient.live(
            registry: registry,
            capabilityFactory: factory,
            policy: policy,
            uuid: .live
        )

        let facet = ServerBackedMessageFacet(
            conversations: conversationsClient,
            tempHistory: storageClient.tempHistory,
            chatClient: chatClient,
            eventEmitter: NoopServerEventEmitter(),
            dateProvider: DateProvider(now: { Date(timeIntervalSince1970: 1_700_010_000) })
        )

        let descriptor = ProviderDescriptor(
            id: UUID(),
            kind: .serverBacked,
            baseURL: "https://example.com"
        )

        let conversationID = UUID()
        let firstMessageID = UUID()
        let secondMessageID = UUID()
        let createdAt = Date(timeIntervalSince1970: 1_700_010_000)

        try await facet.stage(
            ServerBackedMessageStageRequest(
                descriptor: descriptor,
                conversationID: conversationID,
                messageID: firstMessageID,
                text: "First",
                createdAt: createdAt,
                isNewConversation: true
            )
        )

        try await facet.stage(
            ServerBackedMessageStageRequest(
                descriptor: descriptor,
                conversationID: conversationID,
                messageID: secondMessageID,
                text: "Second",
                createdAt: createdAt.addingTimeInterval(1),
                isNewConversation: false
            )
        )

        let requestID = UUID()
        let responseID = UUID()
        let submitResult = try await facet.submit(
            ServerBackedMessageSubmitRequest(
                descriptor: descriptor,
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

        let completion = ConversationResponseCompletedEvent(
            conversationID: conversationID,
            responseID: responseID,
            updatedAt: Date(timeIntervalSince1970: 1_700_010_100)
        )
        await chatClient.registerTerminalEvent(.responseCompleted(completion))

        let sessionKey = SessionKey(
            capability: .llm,
            providerID: descriptor.id,
            descriptor: descriptor
        )
        try await waitForSessionRelease(registry: registry, key: sessionKey)
    }

    func testWillDisconnectEventResetsActiveSessionsWhenPipelineEnabled() async throws {
        let capability = TestCapability()
        let registry = LegacySessionRegistry()
        let sessionRegistry = CapabilitySessionStateRegistry()
        let factory = LlmCapabilityFactory { _ in capability }
        let policy = SessionPolicy(eventBufferLimit: 4)
        let uuid = IdGenerator { UUID() }
        let capabilitySessions = CapabilitySessionRegistry(
            sessionRegistry: sessionRegistry,
            llmFactory: factory,
            sttFactory: .unsupported,
            ttsFactory: .unsupported,
            historyFactory: HistoryCapabilityFactory { _ in
                HistorySession(mode: .noop)
            },
            policy: policy
        )
        let capabilitySessionsClient = CapabilitySessionRegistryClient.live(registry: capabilitySessions)

        let client = ChatClient.live(
            registry: registry,
            capabilityFactory: factory,
            policy: policy,
            uuid: uuid,
            sessionEvents: capabilitySessionsClient.events
        )

        await Task.yield()

        let descriptor = ProviderDescriptor(
            id: UUID(),
            kind: .serverBacked,
            baseURL: "https://example.com"
        )
        let snapshot = ProviderSnapshot(
            id: descriptor.id,
            capability: .llm,
            kind: descriptor.kind,
            label: descriptor.kind.label,
            baseURL: descriptor.baseURL,
            authKind: descriptor.authKind,
            keychainRef: descriptor.keychainRef,
            updatedAt: Date(timeIntervalSince1970: 0)
        )

        let conversationID = UUID()
        await client.setConversationDescriptor(descriptor, conversationID)

        let item = ConversationItemsCreateEvent.Item(text: "hello", id: UUID())
        let request = ConversationItemsCreateEvent(
            request_id: item.id,
            conversation_id: conversationID,
            items: [item]
        )
        let response = ConversationResponseCreateEvent(
            request_id: item.id,
            conversation_id: conversationID,
            reply_to: item.id,
            response_id: UUID(uuidString: "00000000-0000-0000-0000-0000000000AA")!,
            model: "model-a",
            params: nil
        )

        try await capabilitySessionsClient.updateSelection(
            CapabilitySessionSelection(llm: snapshot)
        )
        let connectionID: UUID? = nil
        try await client.submit(request, response, connectionID)

        let key = SessionKey(
            capability: .llm,
            providerID: descriptor.id,
            descriptor: descriptor
        )

        var existing = await registry.existingSession(key: key, as: LlmSession.self)
        XCTAssertNotNil(existing)

        try await capabilitySessionsClient.updateSelection(
            CapabilitySessionSelection(llm: nil)
        )

        try await waitForSessionRelease(registry: registry, key: key)

        existing = await registry.existingSession(key: key, as: LlmSession.self)
        XCTAssertNil(existing)
    }
}

private func waitForSessionRelease(registry: LegacySessionRegistry, key: SessionKey) async throws {
    for _ in 0..<10 {
        if await registry.existingSession(key: key, as: LlmSession.self) == nil {
            return
        }
        try await Task.sleep(nanoseconds: 20_000_000)
    }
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

    func send(_ event: LlmSessionEvent) async {
        await state.yield(event)
        await Task.yield()
    }
}

private actor State {
    typealias CancellationContinuation = CheckedContinuation<LlmResponseCancellation, Error>

    private var inferenceRequests: [LlmInferenceRequest] = []
    private var cancellations: [LlmResponseCancellation] = []
    private var cancellationWaiters: [(UUID, CancellationContinuation)] = []
    private var continuations: [UUID: AsyncStream<LlmSessionEvent>.Continuation] = [:]

    func recordInferenceRequest(_ request: LlmInferenceRequest) {
        inferenceRequests.append(request)
    }

    func recordCancellation(_ cancellation: LlmResponseCancellation) {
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
}
