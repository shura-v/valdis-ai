import XCTest
@testable import Valdis

final class ConversationTitleGeneratorTests: XCTestCase {
    func testSelectedModelIsOnlySentToItsOwnProvider() async throws {
        let storage = try Valdis.Storage.makeInMemoryTestStorage()
        let conversationID = UUID()
        let date = localFacetFixedDate
        try await storage.conversations.create(id: conversationID, createdAt: date, state: .idle)
        for (seq, role) in [MessageRole.user, .assistant].enumerated() {
            try await storage.messages.upsert(MessageSnapshot(
                id: UUID(), conversationId: conversationID, seq: seq, role: role,
                text: role == .user ? "Question" : "Answer", createdAt: date, updatedAt: date
            ))
        }

        let connected = makeProviderSnapshot(kind: .http)
        let models = InvocationRecorder<String>()
        var sessions = makeInferenceSessionsStub(session: makeSessionState(provider: connected))
        sessions.runInferenceEvents = { command in
            await models.record(command.request.modelID)
            return AsyncStream { $0.finish() }
        }
        for (id, model) in [(UUID(), "other-model"), (connected.id, "connected-model")] {
            var selection = ChatSelectionClient.testValue
            selection.llmContext = {
                .init(selection: .init(instanceId: id, resourceID: model, params: nil, updatedAt: date),
                      provider: id == connected.id ? connected : nil)
            }
            let generator = ConversationTitleGenerator(
                conversationRepo: storage.conversations, messageRepo: storage.messages,
                eventEmitter: TestEventEmitter(), inferenceSessions: sessions, chatSelection: selection,
                promptOrchestrator: PromptOrchestrator(promptTemplates: .testValue),
                promptConfigResolver: { _, _ in .init(maxPromptTokens: 512) },
                languageResolver: { "en" }, idGenerator: .live
            )
            _ = await generator.requestGeneration(conversationId: conversationID, force: true, waitForCompletion: true)
        }
        let requestedModels = await models.values()
        XCTAssertEqual(requestedModels, ["connected-model"])
    }
}
