import XCTest
@testable import Valdis
import Vapor

final class InferenceRunnerMessagePersistenceTests: XCTestCase {
    func testLifecycleHandlerPersistsAssistantAttachmentIDs() async throws {
        let storage = try Storage.makeInMemoryTestStorage()
        let eventEmitter = CapturingEventEmitter()
        let handler = InferenceResponseLifecycleHandler(
            conversationRepo: storage.conversations,
            messageRepo: storage.messages,
            eventEmitter: eventEmitter,
            logger: .init(label: "InferenceRunnerMessagePersistenceTests"),
            titleGenerator: nil
        )

        let conversationID = UUID()
        let messageID = UUID()
        let responseID = UUID()
        let now = Date()
        let attachmentIDs = [UUID(), UUID()]
        try await storage.conversations.upsert(
            ConversationSnapshot(
                id: conversationID,
                title: "Test",
                createdAt: now,
                lastActivityAt: now,
                state: .idle
            )
        )

        let message = ConversationItemAddedEvent(
            conversationID: conversationID,
            messageID: messageID,
            seq: 1,
            role: .assistant,
            text: "Generated with image",
            attachmentIDs: attachmentIDs,
            createdAt: now,
            updatedAt: now
        )

        let request = InferenceRequest(
            session: SessionState(capability: .llm, provider: nil, phase: .idle),
            conversationId: conversationID,
            model: "test-model",
            params: nil
        )

        await handler.handle(
            event: .completed(
                message: message,
                completion: ConversationResponseCompletedEvent(
                    conversationID: conversationID,
                    responseID: responseID,
                    updatedAt: now
                )
            ),
            request: request,
            responseId: responseID
        )

        let stored = try await storage.messages.getSnapshot(messageID)
        XCTAssertEqual(stored?.attachmentIDs, attachmentIDs)

        let emitted = await eventEmitter.createdMessages()
        XCTAssertEqual(emitted.first?.attachment_ids, attachmentIDs)
    }

    func testLifecycleHandlerTracksEphemeralResponseStateAndClearsItOnTerminalEvent() async throws {
        let storage = try Storage.makeInMemoryTestStorage()
        let eventEmitter = CapturingEventEmitter()
        let ephemeralStateStore = InferenceResponseEphemeralStateStore()
        let handler = InferenceResponseLifecycleHandler(
            conversationRepo: storage.conversations,
            messageRepo: storage.messages,
            eventEmitter: eventEmitter,
            logger: .init(label: "InferenceRunnerMessagePersistenceTests"),
            titleGenerator: nil,
            ephemeralStateStore: ephemeralStateStore
        )

        let conversationID = UUID()
        let responseID = UUID()
        let toolCallID = UUID()
        let now = Date()
        try await storage.conversations.upsert(
            ConversationSnapshot(
                id: conversationID,
                title: "Test",
                createdAt: now,
                lastActivityAt: now,
                state: .streaming
            )
        )

        let request = InferenceRequest(
            session: SessionState(capability: .llm, provider: nil, phase: .idle),
            conversationId: conversationID,
            model: "test-model",
            params: nil,
            responseID: responseID
        )

        await handler.handle(
            event: .textDelta(
                InferenceTextDeltaEvent(
                    conversationID: conversationID,
                    responseID: responseID,
                    text: "part",
                    updatedAt: now
                )
            ),
            request: request,
            responseId: responseID
        )
        await handler.handle(
            event: .toolCall(
                InferenceToolCallEvent(
                    conversationID: conversationID,
                    responseID: responseID,
                    toolCallID: toolCallID,
                    toolName: NearbyPlacesTool.name,
                    phase: .started,
                    detail: "Resolving",
                    updatedAt: now
                )
            ),
            request: request,
            responseId: responseID
        )

        let activeState = await ephemeralStateStore.snapshot(responseID: responseID)
        XCTAssertEqual(activeState?.conversationID, conversationID)
        XCTAssertEqual(activeState?.accumulatedText, "part")
        XCTAssertEqual(activeState?.activeToolCall?.toolCallID, toolCallID)
        XCTAssertEqual(activeState?.activeToolCall?.toolName, NearbyPlacesTool.name)

        await handler.handle(
            event: .cancelled(
                ConversationResponseCancelledEvent(
                    conversationID: conversationID,
                    responseID: responseID,
                    updatedAt: now
                )
            ),
            request: request,
            responseId: responseID
        )

        let clearedState = await ephemeralStateStore.snapshot(responseID: responseID)
        XCTAssertNil(clearedState)
    }

    func testSupersededStreamReleasesOnlyItsOwnEphemeralState() async throws {
        let storage = try Storage.makeInMemoryTestStorage()
        let states = InferenceResponseEphemeralStateStore()
        let handler = InferenceResponseLifecycleHandler(
            conversationRepo: storage.conversations, messageRepo: storage.messages, eventEmitter: CapturingEventEmitter(),
            logger: .init(label: "InferenceRunnerMessagePersistenceTests"), titleGenerator: nil, ephemeralStateStore: states
        )
        let conversation = UUID(), old = UUID(), current = UUID()
        let request = InferenceRequest(session: makeSessionState(provider: makeProviderSnapshot()), conversationId: conversation, model: "model", params: nil)
        await states.applyTextDelta(.init(conversationID: conversation, responseID: current, text: "current", updatedAt: Date()))
        let stream = AsyncStream<InferenceEvent> { events in
            events.yield(.toolCall(.init(conversationID: conversation, responseID: old, toolCallID: UUID(), toolName: "weather", phase: .started, updatedAt: Date())))
            events.finish()
        }
        await handler.consume(events: stream, request: request, responseId: old)
        let released = await states.snapshot(responseID: old), retained = await states.snapshot(responseID: current)
        XCTAssertNil(released)
        XCTAssertEqual(retained?.accumulatedText, "current")
    }

    func testLifecycleHandlerConsumesIntermediateEventsInOrderBeforeTerminalCompletion() async throws {
        let storage = try Storage.makeInMemoryTestStorage()
        let eventEmitter = CapturingEventEmitter()
        let ephemeralStateStore = InferenceResponseEphemeralStateStore()
        let handler = InferenceResponseLifecycleHandler(
            conversationRepo: storage.conversations,
            messageRepo: storage.messages,
            eventEmitter: eventEmitter,
            logger: .init(label: "InferenceRunnerMessagePersistenceTests"),
            titleGenerator: nil,
            ephemeralStateStore: ephemeralStateStore
        )

        let conversationID = UUID()
        let responseID = UUID()
        let toolCallID = UUID()
        let messageID = UUID()
        let now = Date()
        try await storage.conversations.upsert(
            ConversationSnapshot(
                id: conversationID,
                title: "Test",
                createdAt: now,
                lastActivityAt: now,
                state: .streaming
            )
        )

        let request = InferenceRequest(
            session: SessionState(capability: .llm, provider: nil, phase: .idle),
            conversationId: conversationID,
            model: "test-model",
            params: nil,
            responseID: responseID
        )
        let stream = AsyncStream<InferenceEvent> { continuation in
            continuation.yield(
                .textDelta(
                    InferenceTextDeltaEvent(
                        conversationID: conversationID,
                        responseID: responseID,
                        text: "Hel",
                        updatedAt: now
                    )
                )
            )
            continuation.yield(
                .textDelta(
                    InferenceTextDeltaEvent(
                        conversationID: conversationID,
                        responseID: responseID,
                        text: "lo",
                        updatedAt: now
                    )
                )
            )
            continuation.yield(
                .toolCall(
                    InferenceToolCallEvent(
                        conversationID: conversationID,
                        responseID: responseID,
                        toolCallID: toolCallID,
                        toolName: NearbyPlacesTool.name,
                        phase: .started,
                        detail: "Resolving",
                        updatedAt: now
                    )
                )
            )
            continuation.yield(
                .completed(
                    message: ConversationItemAddedEvent(
                        conversationID: conversationID,
                        messageID: messageID,
                        seq: 1,
                        role: .assistant,
                        text: "Hello",
                        createdAt: now,
                        updatedAt: now
                    ),
                    completion: ConversationResponseCompletedEvent(
                        conversationID: conversationID,
                        responseID: responseID,
                        updatedAt: now
                    )
                )
            )
            continuation.finish()
        }

        await handler.consume(
            events: stream,
            request: request,
            responseId: responseID
        )

        let state = await ephemeralStateStore.snapshot(responseID: responseID)
        XCTAssertNil(state)

        let stored = try await storage.messages.getSnapshot(messageID)
        XCTAssertEqual(stored?.text, "Hello")
    }

    func testLifecycleHandlerPersistsGenericAppErrorCodeForUntypedFailurePayload() async throws {
        let storage = try Storage.makeInMemoryTestStorage()
        let eventEmitter = CapturingEventEmitter()
        let handler = InferenceResponseLifecycleHandler(
            conversationRepo: storage.conversations,
            messageRepo: storage.messages,
            eventEmitter: eventEmitter,
            logger: .init(label: "InferenceRunnerMessagePersistenceTests"),
            titleGenerator: nil
        )

        let conversationID = UUID()
        let responseID = UUID()
        let now = Date()
        try await storage.conversations.upsert(
            ConversationSnapshot(
                id: conversationID,
                title: "Test",
                createdAt: now,
                lastActivityAt: now,
                state: .streaming
            )
        )

        let request = InferenceRequest(
            session: SessionState(capability: .llm, provider: nil, phase: .idle),
            conversationId: conversationID,
            model: "test-model",
            params: nil,
            responseID: responseID
        )

        await handler.handle(
            event: .failed(
                ConversationResponseFailedEvent(
                    conversationID: conversationID,
                    responseID: responseID,
                    error: RealtimeErrorPayload(message: "boom"),
                    updatedAt: now
                )
            ),
            request: request,
            responseId: responseID
        )

        let snapshot = try await storage.conversations.snapshot(conversationID)
        XCTAssertEqual(snapshot?.state, .error)
        XCTAssertEqual(snapshot?.lastErrorMessage, "boom")
        XCTAssertNil(snapshot?.lastAppErrorCode)
    }
}

private actor CapturingEventEmitter: RealtimeEventEmitting {
    private var created: [MessageDTO] = []

    func sendMessageIgnored(id: UUID) async {}

    func sendMessageCreated(_ dto: MessageDTO, conversationId: UUID) async throws {
        created.append(dto)
    }

    func sendMessageUpdated(_ dto: MessageDTO, conversationId: UUID) async throws {}
    func sendConversationStateChanged(_ dto: ConversationDTO) async {}
    func sendConversationDeleted(conversationId: UUID) async {}
    func broadcastToAllConnections(_ event: any RealtimeEvent) async {}
    func sendError(appError: AppError, ws: WebSocket?, conversationId: UUID?, requestId: String?, fallbackDetails: [String: String]) async {}

    func createdMessages() -> [MessageDTO] {
        created
    }
}
