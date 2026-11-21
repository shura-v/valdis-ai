import HTTPTypes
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

    func testHttpTitleGenerationNormalizesWhitespaceSavesAndEmitsEvent() async throws {
        let storage = try Valdis.Storage.makeInMemoryTestStorage()
        let conversationID = UUID()
        let date = localFacetFixedDate
        try await storage.conversations.create(id: conversationID, createdAt: date, state: .idle)
        for (seq, role) in [MessageRole.user, .assistant].enumerated() {
            try await storage.messages.upsert(MessageSnapshot(
                id: UUID(), conversationId: conversationID, seq: seq, role: role,
                text: role == .user ? "Compare Paris and London" : "Paris is warmer.",
                createdAt: date, updatedAt: date
            ))
        }

        let response = AnyLanguageModelFixtureAPI.completions.finalResponse
            .replacingOccurrences(of: "Paris is warmer.", with: "  \\n  Paris vs London\\t\\n  ")
        let transport = AnyLanguageModelFixtureTransport(responses: [response])
        let emitter = TestEventEmitter()
        let generator = try makeHttpTitleGenerator(
            storage: storage,
            transport: transport,
            emitter: emitter
        )

        let result = await generator.requestGeneration(conversationId: conversationID, waitForCompletion: true)
        XCTAssertEqual(result, .started)

        let snapshot = try await storage.conversations.snapshot(conversationID)
        XCTAssertEqual(snapshot?.title, "Paris vs London")

        let stateChanges = await emitter.stateChanges
        XCTAssertEqual(stateChanges.count, 1)
        XCTAssertEqual(stateChanges.first?.id, conversationID)
        XCTAssertEqual(stateChanges.first?.title, "Paris vs London")
        XCTAssertEqual(transport.requests.count, 1)
    }

    func testHttpTitleGenerationFailureDoesNotOverwriteExistingTitle() async throws {
        let storage = try Valdis.Storage.makeInMemoryTestStorage()
        let conversationID = UUID()
        let date = localFacetFixedDate
        try await storage.conversations.create(
            id: conversationID,
            title: "Existing Title",
            createdAt: date,
            state: .idle
        )
        for (seq, role) in [MessageRole.user, .assistant].enumerated() {
            try await storage.messages.upsert(MessageSnapshot(
                id: UUID(), conversationId: conversationID, seq: seq, role: role,
                text: role == .user ? "Compare Paris and London" : "Paris is warmer.",
                createdAt: date, updatedAt: date
            ))
        }

        let transport = AnyLanguageModelFixtureTransport(
            responses: [#"{"error":{"message":"Upstream failure"}}"#],
            status: .internalServerError
        )
        let emitter = TestEventEmitter()
        let generator = try makeHttpTitleGenerator(
            storage: storage,
            transport: transport,
            emitter: emitter
        )

        let result = await generator.requestGeneration(
            conversationId: conversationID,
            force: true,
            waitForCompletion: true
        )
        XCTAssertEqual(result, .started)

        let snapshot = try await storage.conversations.snapshot(conversationID)
        XCTAssertEqual(snapshot?.title, "Existing Title")

        let stateChanges = await emitter.stateChanges
        XCTAssertTrue(stateChanges.isEmpty)
        XCTAssertEqual(transport.requests.count, 1)
    }
}

private func makeHttpTitleGenerator(
    storage: Storage,
    transport: AnyLanguageModelFixtureTransport,
    emitter: TestEventEmitter
) throws -> ConversationTitleGenerator {
    let provider = makeProviderSnapshot(kind: .http, baseURL: "https://fixture.invalid/proxy/v1")
    let state = makeSessionState(provider: provider, phase: .connected)
    let capability = HttpLlmCapability(
        configuration: try .init(apiType: .completions, baseURL: provider.baseURL),
        transport: transport
    )
    let session = LlmSession(snapshot: provider, capability: capability, policy: SessionPolicy())
    let capabilitySessions = CapabilitySessionsClient(
        current: { $0 == .llm ? state : nil },
        observeStream: { _, _ in AsyncStream { $0.finish() } },
        observeHistory: { _ in AsyncStream { $0.finish() } },
        withLlmSession: { body in try await body(session, state) },
        withSttSession: { _ in },
        withTtsSession: { _ in },
        withHistorySession: { _ in },
        historySessionSnapshot: { nil },
        updateInventory: { _, _ in },
        refreshInventory: { _ in },
        ensurePersistentConnections: { }
    )
    let sessions = InferenceSessionsClient.live(capabilitySessions: capabilitySessions)
    var selection = ChatSelectionClient.testValue
    selection.llmContext = {
        .init(
            selection: .init(
                instanceId: provider.id,
                resourceID: "fixture-model",
                params: nil,
                updatedAt: localFacetFixedDate
            ),
            provider: provider
        )
    }
    return ConversationTitleGenerator(
        conversationRepo: storage.conversations,
        messageRepo: storage.messages,
        eventEmitter: emitter,
        inferenceSessions: sessions,
        chatSelection: selection,
        promptOrchestrator: PromptOrchestrator(promptTemplates: .testValue),
        promptConfigResolver: { _, _ in .init(maxPromptTokens: 512) },
        languageResolver: { "en" },
        idGenerator: .live
    )
}
