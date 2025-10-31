import XCTest
import Vapor
@testable import Valdis

@MainActor
final class LocalMessageFacetTests: XCTestCase {
    func testSubmitCreatesConversationAndRunsInference() async throws {
        let storage = try Valdis.Storage.makeInMemoryTestStorage()
        let conversationRepo = storage.conversations
        let messageRepo = storage.messages
        let eventEmitter = TestEventEmitter()
        let runner = InferenceRunnerStub()
        let facet = LocalMessageFacet(
            conversationRepo: conversationRepo,
            messageRepo: messageRepo,
            inferenceRunner: runner,
            eventEmitter: eventEmitter,
            dateProvider: DateProvider(now: { localFacetFixedDate }),
            promptBuilder: LocalPromptBuilder(historyLimit: 40)
        )

        let descriptor = ProviderDescriptor(
            id: UUID(),
            kind: .ollama,
            baseURL: "http://localhost"
        )
        let conversationID = UUID()
        let messageID = UUID()
        let request = LocalMessageRequest(
            descriptor: descriptor,
            conversationID: conversationID,
            messages: [.init(text: "Hello", id: messageID)],
            model: "gemma",
            params: nil,
            source: .ui
        )

        try await facet.submit(request)

        let snapshot = try await conversationRepo.snapshot(conversationID)
        XCTAssertNotNil(snapshot)
        XCTAssertEqual(snapshot?.state, .streaming)
        XCTAssertEqual(snapshot?.isDeleted, false)

        let message = try await messageRepo.getSnapshot(messageID)
        XCTAssertEqual(message?.text, "Hello")
        XCTAssertEqual(message?.role, .user)

        let recorded = await runner.recordedRequests()
        XCTAssertEqual(recorded.count, 1)
        XCTAssertEqual(recorded.first?.prompt, "User: Hello")

        let emittedMessages = await eventEmitter.createdMessages
        XCTAssertEqual(emittedMessages.count, 1)
        XCTAssertEqual(emittedMessages.first?.id, messageID)
        XCTAssertGreaterThan(emittedMessages.first?.seq ?? 0, 0)

        let states = await eventEmitter.stateChanges
        XCTAssertTrue(states.contains { $0.state == .streaming })
    }

    func testSubmitRestoresDeletedConversation() async throws {
        let storage = try Valdis.Storage.makeInMemoryTestStorage()
        let conversationRepo = storage.conversations
        let messageRepo = storage.messages
        let eventEmitter = TestEventEmitter()
        let runner = InferenceRunnerStub()
        let facet = LocalMessageFacet(
            conversationRepo: conversationRepo,
            messageRepo: messageRepo,
            inferenceRunner: runner,
            eventEmitter: eventEmitter,
            dateProvider: DateProvider(now: { localFacetFixedDate }),
            promptBuilder: LocalPromptBuilder(historyLimit: 40)
        )

        let conversationID = UUID()
        try await conversationRepo.create(id: conversationID, createdAt: localFacetFixedDate, state: .idle)
        _ = try await conversationRepo.delete(conversationID)

        let descriptor = ProviderDescriptor(
            id: UUID(),
            kind: .ollama,
            baseURL: "http://localhost"
        )
        let messageID = UUID()
        let request = LocalMessageRequest(
            descriptor: descriptor,
            conversationID: conversationID,
            messages: [.init(text: "Hi again", id: messageID)],
            model: "gemma",
            params: nil,
            source: .ui
        )

        try await facet.submit(request)

        let deletionStateAfter = try await conversationRepo.deletionState(for: conversationID)
        XCTAssertEqual(deletionStateAfter, false)

        let storedMessage = try await messageRepo.getSnapshot(messageID)
        XCTAssertNotNil(storedMessage)
        XCTAssertEqual(storedMessage?.conversationId, conversationID)
    }

    func testSubmitIncludesConversationHistoryInPrompt() async throws {
        let storage = try Valdis.Storage.makeInMemoryTestStorage()
        let conversationRepo = storage.conversations
        let messageRepo = storage.messages
        let eventEmitter = TestEventEmitter()
        let runner = InferenceRunnerStub()
        let facet = LocalMessageFacet(
            conversationRepo: conversationRepo,
            messageRepo: messageRepo,
            inferenceRunner: runner,
            eventEmitter: eventEmitter,
            dateProvider: DateProvider(now: { localFacetFixedDate }),
            promptBuilder: LocalPromptBuilder(historyLimit: 10)
        )

        let conversationID = UUID()
        try await conversationRepo.create(id: conversationID, createdAt: localFacetFixedDate, state: .idle)

        let firstUser = MessageSnapshot(
            id: UUID(),
            conversationId: conversationID,
            seq: 0,
            isDeleted: false,
            role: .user,
            text: "My name is Alice",
            createdAt: localFacetFixedDate,
            updatedAt: localFacetFixedDate
        )
        try await messageRepo.upsert(firstUser)

        let assistantReply = MessageSnapshot(
            id: UUID(),
            conversationId: conversationID,
            seq: 0,
            isDeleted: false,
            role: .assistant,
            text: "Nice to meet you, Alice!",
            createdAt: localFacetFixedDate.addingTimeInterval(1),
            updatedAt: localFacetFixedDate.addingTimeInterval(1)
        )
        try await messageRepo.upsert(assistantReply)

        let messageID = UUID()
        let request = LocalMessageRequest(
            descriptor: ProviderDescriptor(id: UUID(), kind: .ollama, baseURL: "http://localhost"),
            conversationID: conversationID,
            messages: [.init(text: "What is my name?", id: messageID)],
            model: "gemma",
            params: nil,
            source: .ui
        )

        try await facet.submit(request)

        let recorded = await runner.recordedRequests()
        XCTAssertEqual(recorded.count, 1)
        let expectedPrompt = "User: My name is Alice\n\nAssistant: Nice to meet you, Alice!\n\nUser: What is my name?"
        XCTAssertEqual(recorded.first?.prompt, expectedPrompt)
    }

    func testSubmitRejectsServerBackedProvider() async throws {
        let storage = try Valdis.Storage.makeInMemoryTestStorage()
        let facet = LocalMessageFacet(
            conversationRepo: storage.conversations,
            messageRepo: storage.messages,
            inferenceRunner: InferenceRunnerStub(),
            eventEmitter: TestEventEmitter(),
            dateProvider: DateProvider(now: { localFacetFixedDate })
        )

        let descriptor = ProviderDescriptor(
            id: UUID(),
            kind: .serverBacked,
            baseURL: "https://example.com"
        )
        let request = LocalMessageRequest(
            descriptor: descriptor,
            conversationID: UUID(),
            messages: [.init(text: "Hello", id: UUID())],
            model: "remote",
            params: nil,
            source: .ui
        )

        await XCTAssertThrowsErrorAsync(try await facet.submit(request)) { error in
            guard case let LocalMessageFacetError.serverBackedProvider(kind) = error else {
                XCTFail("Unexpected error: \(error)")
                return
            }
            XCTAssertEqual(kind, .serverBacked)
        }
    }
}

private let localFacetFixedDate = Date(timeIntervalSince1970: 1_700_000_000)

private actor InferenceRunnerStub: InferenceRunning {
    private(set) var recorded: [InferenceRequest] = []

    func run(_ request: InferenceRequest) async throws {
        recorded.append(request)
    }

    func recordedRequests() -> [InferenceRequest] {
        recorded
    }
}

private actor TestEventEmitter: RealtimeEventEmitting {
    private(set) var createdMessages: [MessageDTO] = []
    private(set) var stateChanges: [ConversationDTO] = []

    func sendConversationMessageIgnored(id _: UUID, connectionId _: UUID) async {}

    func sendConversationMessageCreated(
        _ dto: MessageDTO,
        conversationId _: UUID,
        initiating _: UUID?
    ) async throws {
        createdMessages.append(dto)
    }

    func sendConversationMessageUpdated(
        _ dto: MessageDTO,
        conversationId _: UUID,
        initiating _: UUID?
    ) async throws {
        createdMessages.append(dto)
    }

    func sendConversationStateChanged(
        _ dto: ConversationDTO,
        excluding _: UUID?
    ) async {
        stateChanges.append(dto)
    }

    func broadcastToAllConnections(
        _ event: any RealtimeEvent,
        excluding _: UUID?
    ) async {
        if let updated = event as? ConversationUpdatedEvent {
            stateChanges.append(updated.conversation)
        }
        if let created = event as? ConversationCreatedEvent, let dto = created.conversation {
            stateChanges.append(dto)
        }
    }

    func sendError(
        msg _: String,
        ws _: WebSocket?,
        connectionId _: UUID?,
        details _: [String: String]
    ) async {}
}

private extension XCTestCase {
    func XCTAssertThrowsErrorAsync(
        _ expression: @autoclosure () async throws -> Void,
        _ errorHandler: (Error) -> Void
    ) async {
        do {
            try await expression()
            XCTFail("Expected error")
        } catch {
            errorHandler(error)
        }
    }
}
