import XCTest
@testable import Valdis
import Vapor

final class InferenceRunnerMessagePersistenceTests: XCTestCase {
    func testHandleMessageCreatedPersistsAssistantAttachmentIDs() async throws {
        let storage = try Storage.makeInMemoryTestStorage()
        let eventEmitter = CapturingEventEmitter()
        let runner = InferenceRunner(
            conversationRepo: storage.conversations,
            messageRepo: storage.messages,
            runtimeStore: ConversationRuntimeStore(),
            eventEmitter: eventEmitter,
            idGenerator: .deterministic,
            promptOrchestrator: PromptOrchestrator(promptTemplates: .testValue)
        )

        let conversationID = UUID()
        let messageID = UUID()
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

        let event = ConversationItemAddedEvent(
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

        await runner.handleMessageCreated(event, request: request)

        let stored = try await storage.messages.getSnapshot(messageID)
        XCTAssertEqual(stored?.attachmentIDs, attachmentIDs)

        let emitted = await eventEmitter.createdMessages()
        XCTAssertEqual(emitted.first?.attachment_ids, attachmentIDs)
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
    func sendError(msg: String, ws: WebSocket?, conversationId: UUID?, details: [String: String]) async {}

    func createdMessages() -> [MessageDTO] {
        created
    }
}
