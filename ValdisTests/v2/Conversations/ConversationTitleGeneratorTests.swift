import XCTest
import Vapor
@testable import Valdis

final class ConversationTitleGeneratorTests: XCTestCase {
    func testGeneratesTitleAndBroadcastsUpdate() async throws {
        let storage = try Storage.makeInMemoryTestStorage()
        let conversationRepo = storage.conversations
        let messageRepo = storage.messages

        let conversationId = UUID()
        try await conversationRepo.create(
            id: conversationId,
            title: nil,
            createdAt: Date(),
            state: .idle
        )

        let baseDate = Date()
        let userMessage = MessageSnapshot(
            id: UUID(),
            conversationId: conversationId,
            seq: 1,
            isDeleted: false,
            role: .user,
            text: "Where should I travel in Italy?",
            createdAt: baseDate,
            updatedAt: baseDate
        )
        let assistantMessage = MessageSnapshot(
            id: UUID(),
            conversationId: conversationId,
            seq: 2,
            isDeleted: false,
            role: .assistant,
            text: "Consider Rome for history and Florence for art.",
            createdAt: baseDate.addingTimeInterval(1),
            updatedAt: baseDate.addingTimeInterval(1)
        )
        try await messageRepo.upsert(userMessage)
        try await messageRepo.upsert(assistantMessage)

        let provider = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .ollama,
            label: "Ollama",
            baseURL: "http://localhost"
        )
        let sessionState = SessionState(
            capability: .llm,
            provider: provider,
            phase: .connected,
            failure: nil
        )

        let inferenceRequest = InferenceRequest(
            session: sessionState,
            conversationId: conversationId,
            model: "llama3",
            params: nil,
            requestID: nil,
            responseID: nil,
            replyToMessageID: nil,
            history: [],
            promptMode: .text
        )

        let inferenceClient = InferenceSessionsClient(
            current: { _ in nil },
            observeStream: { _, _ in AsyncStream { $0.finish() } },
            withSession: { _, _ in },
            runInference: { command in
                let tail = command.request.promptEnvelope?.history.last
                XCTAssertEqual(tail?.role, .user)
                XCTAssertEqual(tail?.content, "TITLE_PROMPT")
                let message = ConversationItemAddedEvent(
                    conversationID: UUID(),
                    messageID: UUID(),
                    seq: 1,
                    role: .assistant,
                    text: "Italian Highlights",
                    createdAt: Date(),
                    updatedAt: Date(),
                    isDeleted: false
                )
                let completion = ConversationResponseCompletedEvent(
                    conversationID: message.conversationID,
                    responseID: UUID(),
                    updatedAt: Date()
                )
                return .completed(message: message, completion: completion)
            },
            resumeInference: { _ in
                throw InferenceSessionsError.sessionUnavailable(.llm)
            },
            cancelInference: { _ in }
        )

        let eventEmitter = RecordingEventEmitter()
        let promptTemplates = PromptTemplateClient.testValue
        let promptOrchestrator = PromptOrchestrator(promptTemplates: promptTemplates)
        let generator = ConversationTitleGenerator(
            conversationRepo: conversationRepo,
            messageRepo: messageRepo,
            eventEmitter: eventEmitter,
            inferenceSessions: inferenceClient,
            chatSelection: .testValue,
            promptOrchestrator: promptOrchestrator,
            promptConfigResolver: { _, _ in
                PromptOrchestratorConfig(
                    historyLimit: 40,
                    contextWindowTokens: 2048,
                    tokenizer: .noOp
                )
            },
            languageResolver: { "en" },
            idGenerator: .live
        )

        await generator.requestGeneration(
            conversationId: conversationId,
            request: inferenceRequest
        )

        try await Task.sleep(nanoseconds: 200_000_000)

        let updatedSnapshot = try await conversationRepo.snapshot(conversationId)
        XCTAssertEqual(updatedSnapshot?.title, "Italian Highlights")

        let events = await eventEmitter.broadcastedEvents
        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(events.first?.conversation_id, conversationId)
        XCTAssertEqual(events.first?.conversation.title, "Italian Highlights")
    }
}

private actor RecordingEventEmitter: RealtimeEventEmitting {
    private(set) var broadcastedEvents: [ConversationUpdatedEvent] = []

    func sendMessageIgnored(id: UUID) async {}
    func sendMessageCreated(_ dto: MessageDTO, conversationId: UUID) async throws {}
    func sendMessageUpdated(_ dto: MessageDTO, conversationId: UUID) async throws {}
    func sendConversationStateChanged(_ dto: ConversationDTO) async {}

    func broadcastToAllConnections(_ event: any RealtimeEvent) async {
        if let updated = event as? ConversationUpdatedEvent {
            broadcastedEvents.append(updated)
        }
    }

    func sendError(
        msg: String,
        ws: WebSocket?,
        conversationId: UUID?,
        details: [String: String]
    ) async {}
}
