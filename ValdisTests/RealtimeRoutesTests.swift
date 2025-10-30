import Foundation
import Vapor
import XCTest
@testable import Valdis

@MainActor
final class RealtimeRoutesTests: XCTestCase {
    func testHandleProviderResponseCreateRestoresDeletedConversation() async throws {
        let storage = try Valdis.Storage.makeInMemoryTestStorage()
        let baseDate = Date(timeIntervalSince1970: 1_000)
        let conversationId = UUID()
        let userMessageId = UUID()
        let assistantMessageId = UUID()

        let conversationRepo = storage.conversations
        try await conversationRepo.create(
            id: conversationId,
            createdAt: baseDate,
            state: .idle
        )
        _ = try await conversationRepo.delete(conversationId)
        let deletedSnapshot = try await conversationRepo.snapshot(conversationId)
        XCTAssertNil(deletedSnapshot)

        let selection = SelectionContext()
        selection.llmProvider = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .ollama,
            label: "Local",
            baseURL: "http://localhost"
        )

        let system = makeSystemUnderTest(
            storage: storage,
            selection: selection,
            conversationId: conversationId,
            userMessageId: userMessageId,
            assistantMessageId: assistantMessageId,
            baseDate: baseDate
        )

        let event = ProviderResponseCreateEvent(
            conversation_id: conversationId,
            messages: [
                ProviderResponseCreateEvent.Message(
                    text: "Hello",
                    id: userMessageId
                )
            ],
            model: "local-model",
            params: nil
        )
        let connectionId = UUID()

        await system.routes.handleProviderResponseCreate(event, connectionId: connectionId)
        await system.eventEmitter.waitForCreatedMessages(count: 2)
        await system.eventEmitter.waitForStateChanges(count: 2)

        let restored = try await system.conversationRepo.snapshot(conversationId)
        XCTAssertNotNil(restored)
        XCTAssertEqual(restored?.isDeleted, false)
        XCTAssertEqual(restored?.state, .idle)

        let wasPersistedBeforeInference = await system.persistenceProbe.value()
        XCTAssertTrue(wasPersistedBeforeInference)

        let storedUser = try await system.messageRepo.getSnapshot(userMessageId)
        XCTAssertEqual(storedUser?.conversationId, conversationId)
        XCTAssertEqual(storedUser?.role, .user)

        let storedAssistant = try await system.messageRepo.getSnapshot(assistantMessageId)
        XCTAssertEqual(storedAssistant?.conversationId, conversationId)
        XCTAssertEqual(storedAssistant?.role, .assistant)

        let states = await system.eventEmitter.recordedStates()
        let stateNames = states.map { String(describing: $0.state) }
        XCTAssertEqual(stateNames, ["streaming", "idle"])
        
        let emittedMessages = await system.eventEmitter.recordedMessages()
        XCTAssertEqual(emittedMessages.count, 2)
        XCTAssertEqual(emittedMessages.first?.id, userMessageId)
        XCTAssertEqual(emittedMessages.first?.role, .user)
        XCTAssertEqual(emittedMessages.last?.id, assistantMessageId)
        XCTAssertEqual(emittedMessages.last?.role, .assistant)

        let errors = await system.eventEmitter.recordedErrors()
        XCTAssertTrue(errors.isEmpty)
    }

    func testHandleProviderResponseCreateCreatesConversationWhenMissing() async throws {
        let storage = try Valdis.Storage.makeInMemoryTestStorage()
        let baseDate = Date(timeIntervalSince1970: 2_000)
        let conversationId = UUID()
        let userMessageId = UUID()
        let assistantMessageId = UUID()

        let selection = SelectionContext()
        selection.llmProvider = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .ollama,
            label: "Local",
            baseURL: "http://localhost"
        )

        let system = makeSystemUnderTest(
            storage: storage,
            selection: selection,
            conversationId: conversationId,
            userMessageId: userMessageId,
            assistantMessageId: assistantMessageId,
            baseDate: baseDate
        )

        let missingSnapshot = try await system.conversationRepo.snapshot(conversationId)
        XCTAssertNil(missingSnapshot)

        let event = ProviderResponseCreateEvent(
            conversation_id: conversationId,
            messages: [
                ProviderResponseCreateEvent.Message(
                    text: "Hi there",
                    id: userMessageId
                )
            ],
            model: "local-model",
            params: nil
        )
        let connectionId = UUID()

        await system.routes.handleProviderResponseCreate(event, connectionId: connectionId)
        await system.eventEmitter.waitForCreatedMessages(count: 2)
        await system.eventEmitter.waitForStateChanges(count: 2)

        let snapshot = try await system.conversationRepo.snapshot(conversationId)
        XCTAssertNotNil(snapshot)
        XCTAssertEqual(snapshot?.isDeleted, false)
        XCTAssertEqual(snapshot?.state, .idle)

        let wasPersistedBeforeInference = await system.persistenceProbe.value()
        XCTAssertTrue(wasPersistedBeforeInference)

        let storedUser = try await system.messageRepo.getSnapshot(userMessageId)
        XCTAssertEqual(storedUser?.conversationId, conversationId)
        XCTAssertEqual(storedUser?.role, .user)

        let storedAssistant = try await system.messageRepo.getSnapshot(assistantMessageId)
        XCTAssertEqual(storedAssistant?.conversationId, conversationId)
        XCTAssertEqual(storedAssistant?.role, .assistant)

        let states = await system.eventEmitter.recordedStates()
        let stateNames = states.map { String(describing: $0.state) }
        XCTAssertEqual(stateNames, ["streaming", "idle"])
        
        let emittedMessages = await system.eventEmitter.recordedMessages()
        XCTAssertEqual(emittedMessages.count, 2)
        XCTAssertEqual(emittedMessages.first?.id, userMessageId)
        XCTAssertEqual(emittedMessages.first?.role, .user)
        XCTAssertEqual(emittedMessages.last?.id, assistantMessageId)
        XCTAssertEqual(emittedMessages.last?.role, .assistant)

        let errors = await system.eventEmitter.recordedErrors()
        XCTAssertTrue(errors.isEmpty)
    }
}

private struct SystemUnderTest {
    let routes: RealtimeRoutes
    let conversationRepo: ConversationRepo
    let messageRepo: MessageRepo
    let eventEmitter: TestEventEmitter
    let persistenceProbe: PersistenceProbe
}

private func makeSystemUnderTest(
    storage: Valdis.Storage,
    selection: SelectionContext,
    conversationId: UUID,
    userMessageId: UUID,
    assistantMessageId: UUID,
    baseDate: Date
) -> SystemUnderTest {
    let conversationRepo = storage.conversations
    let messageRepo = storage.messages
    let eventEmitter = TestEventEmitter()
    let persistenceProbe = PersistenceProbe()
    let inferenceStore = InferenceContextStore()
    let responseId = UUID(uuidString: "11111111-1111-1111-1111-111111111111") ?? UUID()
    let idGenerator = IdGenerator { responseId }

    let context = LlmRealtimeContext(
        conversationRepo: conversationRepo,
        messageRepo: messageRepo,
        inferenceStore: inferenceStore,
        idGenerator: idGenerator,
        dateProvider: DateProvider(now: { baseDate }),
        eventEmitter: eventEmitter
    )

    let realtimeDeps = RealtimeDependencies(
        clientHub: ClientHub(),
        socketStore: SocketStore(),
        context: context
    )

    let capabilityFactory = LlmCapabilityFactory { _ in
        let assistantEvent = ServerBackedLLMMessageCreatedEvent(
            conversationID: conversationId,
            messageID: assistantMessageId,
            seq: 2,
            role: .assistant,
            text: "Assistant reply",
            createdAt: baseDate.addingTimeInterval(0.5),
            updatedAt: baseDate.addingTimeInterval(0.5)
        )
        let completionEvent = ServerBackedLLMResponseCompletedEvent(
            conversationID: conversationId,
            responseID: responseId,
            updatedAt: baseDate.addingTimeInterval(1)
        )
        return StubLlmCapability(
            events: [.messageCreated(assistantEvent), .responseCompleted(completionEvent)],
            onCreateResponse: { _ in
                if try await messageRepo.getSnapshot(userMessageId) != nil {
                    await persistenceProbe.mark()
                }
            }
        )
    }

    let routes = RealtimeRoutes(
        storage: storage,
        realtimeDeps: realtimeDeps,
        selection: selection,
        sessions: .unimplemented,
        llmCapabilityFactory: capabilityFactory,
        sessionPolicy: SessionPolicy()
    )

    return SystemUnderTest(
        routes: routes,
        conversationRepo: conversationRepo,
        messageRepo: messageRepo,
        eventEmitter: eventEmitter,
        persistenceProbe: persistenceProbe
    )
}

private actor TestEventEmitter: RealtimeEventEmitting {
    private var createdMessages: [MessageDTO] = []
    private var stateChanges: [ConversationDTO] = []
    private var errors: [String] = []
    private var stateWaiters: [(Int, CheckedContinuation<Void, Never>)] = []
    private var messageWaiters: [(Int, CheckedContinuation<Void, Never>)] = []

    func sendConversationMessageIgnored(id _: UUID, connectionId _: UUID) async {}

    func sendConversationMessageCreated(
        _ dto: MessageDTO,
        conversationId _: UUID,
        initiating _: UUID?
    ) async throws {
        createdMessages.append(dto)
        resumeMessageWaitersIfNeeded()
    }

    func sendConversationMessageUpdated(
        _ dto: MessageDTO,
        conversationId _: UUID,
        initiating _: UUID?
    ) async throws {
        createdMessages.append(dto)
        resumeMessageWaitersIfNeeded()
    }

    func sendConversationStateChanged(
        _ dto: ConversationDTO,
        excluding _: UUID?
    ) async {
        stateChanges.append(dto)
        resumeStateWaitersIfNeeded()
    }

    func broadcastToAllConnections(
        _ event: any RealtimeEvent,
        excluding _: UUID?
    ) async {
        if let dto = event as? ConversationUpdatedEvent {
            stateChanges.append(dto.conversation)
            resumeStateWaitersIfNeeded()
        }
    }

    func sendError(
        msg: String,
        ws _: WebSocket?,
        connectionId _: UUID?,
        details _: [String: String]
    ) async {
        errors.append(msg)
    }

    func waitForStateChanges(count: Int) async {
        if stateChanges.count >= count {
            return
        }
        await withCheckedContinuation { continuation in
            stateWaiters.append((count, continuation))
        }
    }

    func waitForCreatedMessages(count: Int) async {
        if createdMessages.count >= count {
            return
        }
        await withCheckedContinuation { continuation in
            messageWaiters.append((count, continuation))
        }
    }

    func recordedStates() -> [ConversationDTO] {
        stateChanges
    }

    func recordedMessages() -> [MessageDTO] {
        createdMessages
    }

    func recordedErrors() -> [String] {
        errors
    }

    private func resumeStateWaitersIfNeeded() {
        guard stateWaiters.isEmpty == false else { return }
        var remaining: [(Int, CheckedContinuation<Void, Never>)] = []
        for (expected, continuation) in stateWaiters {
            if stateChanges.count >= expected {
                continuation.resume()
            } else {
                remaining.append((expected, continuation))
            }
        }
        stateWaiters = remaining
    }

    private func resumeMessageWaitersIfNeeded() {
        guard messageWaiters.isEmpty == false else { return }
        var remaining: [(Int, CheckedContinuation<Void, Never>)] = []
        for (expected, continuation) in messageWaiters {
            if createdMessages.count >= expected {
                continuation.resume()
            } else {
                remaining.append((expected, continuation))
            }
        }
        messageWaiters = remaining
    }
}

private actor PersistenceProbe {
    private var didPersist = false

    func mark() {
        didPersist = true
    }

    func value() -> Bool {
        didPersist
    }
}

private struct StubLlmCapability: LlmCapability {
    var modelProvisioning: ModelProvisioning? = nil
    var conversationsFacet: LlmConversationsFacet? = nil
    let eventsSequence: [LlmSessionEvent]
    let onCreateResponse: @Sendable (LlmInferenceRequest) async throws -> Void
    let onCancelResponse: @Sendable (LlmResponseCancellation) async throws -> Void

    init(
        events: [LlmSessionEvent],
        onCreateResponse: @escaping @Sendable (LlmInferenceRequest) async throws -> Void = { _ in },
        onCancelResponse: @escaping @Sendable (LlmResponseCancellation) async throws -> Void = { _ in }
    ) {
        self.eventsSequence = events
        self.onCreateResponse = onCreateResponse
        self.onCancelResponse = onCancelResponse
    }

    func listModels(_ request: LlmModelListRequest) async throws {}

    func createResponse(_ request: LlmInferenceRequest) async throws {
        try await onCreateResponse(request)
    }

    func cancelResponse(_ cancellation: LlmResponseCancellation) async throws {
        try await onCancelResponse(cancellation)
    }

    func events() -> AsyncStream<LlmSessionEvent> {
        AsyncStream { continuation in
            for event in eventsSequence {
                continuation.yield(event)
            }
            continuation.finish()
        }
    }
}
