@testable import Valdis
import Foundation
import SwiftData
import Vapor
import XCTest

final class OllamaProviderRealtimeTests: XCTestCase {
    func testHandleProviderResponseCreateCreatesMessagesAndStartsInference() async throws {
        let conversationId = UUID()
        let baseDate = Date(timeIntervalSince1970: 42)
        let connectionId = UUID()
        let userMessageId = UUID()
        let assistantMessageId = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
        let inferenceId = UUID(uuidString: "00000000-0000-0000-0000-000000000002")!

        let conversationRepo = TestConversationRepo(
            snapshot: ConversationSnapshot(
                id: conversationId,
                title: nil,
                createdAt: baseDate,
                lastActivityAt: baseDate,
                state: .idle
            )
        )
        let messageRepo = TestMessageRepo()
        let inferenceStore = InferenceContextStore()
        let graphRunner = TestGraphRunner(result: "assistant reply")
        let emitter = TestEventEmitter()
        var uuidSequence = [inferenceId, assistantMessageId]
        let uuidGenerator = UUIDGenerator { uuidSequence.removeFirst() }
        let dateProvider = DateProvider(now: { baseDate })

        let provider = try OllamaProvider(baseURL: "http://localhost")
        provider.configureRealtimeContext(
            LLMProviderRealtimeContext(
                conversationRepo: conversationRepo,
                messageRepo: messageRepo,
                inferenceStore: inferenceStore,
                graphRunner: graphRunner,
                uuidGenerator: uuidGenerator,
                dateProvider: dateProvider,
                eventEmitter: emitter
            )
        )

        let event = ProviderResponseCreateEvent(
            conversation_id: conversationId,
            messages: [ProviderResponseCreateEvent.Message(text: "  hello  ", id: userMessageId)],
            model: "model",
            params: nil
        )

        await provider.handleProviderResponseCreate(event, connectionId: connectionId)

        try await waitUntil({ await emitter.createdMessages.count >= 2 })

        let createdMessages = await emitter.createdMessages
        XCTAssertEqual(createdMessages.count, 2)
        XCTAssertEqual(createdMessages.first?.message.id, userMessageId)
        XCTAssertEqual(createdMessages.first?.initiating, connectionId)
        XCTAssertEqual(createdMessages.last?.initiating, nil)

        let storedMessages = await messageRepo.allMessages()
        XCTAssertEqual(storedMessages.count, 2)
        XCTAssertEqual(storedMessages.first?.text, "hello")
        XCTAssertEqual(storedMessages.last?.role, .assistant)

        let stateChanges = await emitter.stateChanges
        XCTAssertEqual(stateChanges.count, 2)
        XCTAssertEqual(stateChanges.first?.conversation.id, conversationId)
        XCTAssertEqual(stateChanges.first?.conversation.state, .streaming)
        XCTAssertEqual(stateChanges.last?.conversation.state, .idle)

        let updatedConversation = try await conversationRepo.snapshot(conversationId)
        XCTAssertEqual(updatedConversation?.state, .idle)
        let hasActive = await inferenceStore.hasActiveInference(for: conversationId)
        XCTAssertFalse(hasActive)
    }

    func testHandleProviderResponseCreateIgnoresExistingMessages() async throws {
        let conversationId = UUID()
        let baseDate = Date(timeIntervalSince1970: 42)
        let connectionId = UUID()
        let existingMessageId = UUID()

        let conversationRepo = TestConversationRepo(
            snapshot: ConversationSnapshot(
                id: conversationId,
                title: nil,
                createdAt: baseDate,
                lastActivityAt: baseDate,
                state: .idle
            )
        )
        let messageRepo = TestMessageRepo(messages: [
            existingMessageId: MessageSnapshot(
                id: existingMessageId,
                conversationId: conversationId,
                seq: 0,
                role: .user,
                text: "hello",
                createdAt: baseDate,
                updatedAt: baseDate
            )
        ])
        let inferenceStore = InferenceContextStore()
        let emitter = TestEventEmitter()
        let provider = try OllamaProvider(baseURL: "http://localhost")
        provider.configureRealtimeContext(
            LLMProviderRealtimeContext(
                conversationRepo: conversationRepo,
                messageRepo: messageRepo,
                inferenceStore: inferenceStore,
                graphRunner: TestGraphRunner(result: "unused"),
                uuidGenerator: .live,
                dateProvider: DateProvider(now: { baseDate }),
                eventEmitter: emitter
            )
        )

        let event = ProviderResponseCreateEvent(
            conversation_id: conversationId,
            messages: [ProviderResponseCreateEvent.Message(text: "hello", id: existingMessageId)],
            model: "model",
            params: nil
        )

        await provider.handleProviderResponseCreate(event, connectionId: connectionId)

        try await Task.sleep(nanoseconds: 50_000_000)

        XCTAssertEqual(await emitter.ignoredMessages, [existingMessageId])
        XCTAssertTrue((await emitter.createdMessages).isEmpty)
        XCTAssertTrue((await emitter.stateChanges).isEmpty)
        let hasActive = await inferenceStore.hasActiveInference(for: conversationId)
        XCTAssertFalse(hasActive)
    }

    func testRealtimeRoutesDelegatesProviderResponseToResolvedProvider() async throws {
        let modelContainer = try ModelContainer(
            for: [Conversation.self, Message.self],
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let settings = await MainActor.run { AppSettings(defaults: InMemoryDefaults()) }
        let deps = AppDependencies(container: modelContainer, appSettings: settings)
        let selection = SelectionContext()
        let emitter = TestEventEmitter()
        let clientHub = ClientHub()
        let socketStore = SocketStore()
        let inferenceStore = InferenceContextStore()
        let stubProvider = StubLLMProvider()
        deps.llmProviderFactoryOverride = { _ in stubProvider }
        let providerInstance = ProviderInstance.make(
            capability: .llm,
            providerKind: .ollama,
            connectionType: .remote
        )
        selection.llmProvider = providerInstance
        selection.llm = RoleSelectionSnapshot(
            instanceId: providerInstance.id,
            resourceID: "",
            params: nil,
            updatedAt: Date()
        )
        let routes = RealtimeRoutes(
            deps: deps,
            selection: selection,
            graphRunner: GraphRunner(deps: deps, selection: selection),
            clientHub: clientHub,
            socketStore: socketStore,
            inferenceStore: inferenceStore,
            eventEmitter: emitter,
            uuidGenerator: .live,
            dateProvider: .live
        )

        let event = ProviderResponseCreateEvent(
            conversation_id: UUID(),
            messages: [],
            model: "model",
            params: nil
        )

        await routes.handleProviderResponseCreate(event, connectionId: UUID())

        XCTAssertEqual(stubProvider.receivedEvents.count, 1)
        XCTAssertEqual(stubProvider.receivedEvents.first?.model, "model")
    }

    // MARK: - Helpers

    private func waitUntil(
        _ condition: @escaping @Sendable () async -> Bool,
        timeout: TimeInterval = 1,
        pollInterval: UInt64 = 10_000_000
    ) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while await condition() == false {
            if Date() > deadline { throw XCTWaiter.Error.timedOut }
            try await Task.sleep(nanoseconds: pollInterval)
        }
    }
}

// MARK: - Test doubles

private actor TestConversationRepo: ConversationRepository {
    private var snapshotStorage: ConversationSnapshot

    init(snapshot: ConversationSnapshot) {
        self.snapshotStorage = snapshot
    }

    func snapshot(_ id: UUID) async throws -> ConversationSnapshot? {
        guard snapshotStorage.id == id else { return nil }
        return snapshotStorage
    }

    func markActivity(conversationId: UUID, at date: Date) async throws {
        guard snapshotStorage.id == conversationId else { return }
        snapshotStorage = ConversationSnapshot(
            id: snapshotStorage.id,
            title: snapshotStorage.title,
            createdAt: snapshotStorage.createdAt,
            lastActivityAt: date,
            state: snapshotStorage.state
        )
    }

    func updateState(conversationId: UUID, state: ConversationState) async throws {
        guard snapshotStorage.id == conversationId else { return }
        snapshotStorage = ConversationSnapshot(
            id: snapshotStorage.id,
            title: snapshotStorage.title,
            createdAt: snapshotStorage.createdAt,
            lastActivityAt: snapshotStorage.lastActivityAt,
            state: state
        )
    }
}

private actor TestMessageRepo: MessageRepository {
    private var storage: [UUID: MessageSnapshot]

    init(messages: [UUID: MessageSnapshot] = [:]) {
        self.storage = messages
    }

    func getSnapshot(_ id: UUID) async throws -> MessageSnapshot? {
        storage[id]
    }

    func insert(_ value: MessageSnapshot) async throws {
        storage[value.id] = value
    }

    func allMessages() async -> [MessageSnapshot] {
        Array(storage.values).sorted { lhs, rhs in
            if lhs.createdAt == rhs.createdAt {
                return lhs.id.uuidString < rhs.id.uuidString
            }
            return lhs.createdAt < rhs.createdAt
        }
    }
}

private struct TestGraphRunner: GraphRunning {
    let result: String

    func run(runId: String, conversationId: UUID, model: String, params: LLMParams?) async throws -> String {
        result
    }
}

private actor TestEventEmitter: RealtimeEventEmitting {
    struct CreatedRecord {
        let message: MessageDTO
        let conversationId: UUID
        let initiating: UUID?
    }

    private(set) var ignoredMessages: [UUID] = []
    private(set) var createdMessages: [CreatedRecord] = []
    private(set) var stateChanges: [ConversationDTO] = []
    private(set) var errors: [(String, [String: String])] = []

    func sendConversationMessageIgnored(id: UUID, connectionId _: UUID) async {
        ignoredMessages.append(id)
    }

    func sendConversationMessageCreated(
        _ dto: MessageDTO,
        conversationId: UUID,
        initiating: UUID?
    ) async throws {
        createdMessages.append(CreatedRecord(message: dto, conversationId: conversationId, initiating: initiating))
    }

    func sendConversationMessageUpdated(
        _ dto: MessageDTO,
        conversationId: UUID,
        initiating: UUID?
    ) async throws {
        createdMessages.append(CreatedRecord(message: dto, conversationId: conversationId, initiating: initiating))
    }

    func sendConversationStateChanged(
        _ dto: ConversationDTO,
        excluding _: UUID?
    ) async {
        stateChanges.append(dto)
    }

    func broadcastToAllConnections(
        _ event: RealtimeEvent,
        excluding _: UUID?
    ) async {
        if let conversationUpdated = event as? ConversationUpdatedEvent {
            stateChanges.append(conversationUpdated.conversation)
        }
    }

    func sendError(
        msg: String,
        ws _: WebSocket?,
        connectionId _: UUID?,
        details: [String: String]
    ) async {
        errors.append((msg, details))
    }
}

private final class StubLLMProvider: LLMProvider {
    private(set) var receivedEvents: [ProviderResponseCreateEvent] = []

    func probeConnection() async throws {}

    func listModels() async throws -> [String] { [] }

    func startStreamingCompletion(model: String, promptParts: [String]) -> AsyncThrowingStream<LLMStreamEvent, Error> {
        AsyncThrowingStream { _ in }
    }

    func handleProviderResponseCreate(_ event: ProviderResponseCreateEvent, connectionId _: UUID) async {
        receivedEvents.append(event)
    }
}

private final class InMemoryDefaults: DefaultsService {
    private var storage: [String: Data] = [:]

    func get<Value>(_ type: Value.Type, forKey key: DefaultsKey<Value>) -> Value? where Value : Decodable, Value : Encodable {
        guard let data = storage[key.rawValue] else { return nil }
        return try? JSONDecoder().decode(Value.self, from: data)
    }

    func set<Value>(_ value: Value?, forKey key: DefaultsKey<Value>) where Value : Decodable, Value : Encodable {
        guard let value else {
            storage.removeValue(forKey: key.rawValue)
            return
        }
        storage[key.rawValue] = try? JSONEncoder().encode(value)
    }

    func remove<Value>(_ key: DefaultsKey<Value>) {
        storage.removeValue(forKey: key.rawValue)
    }

    func observe<Value>(_ key: DefaultsKey<Value>) -> AsyncStream<Value?> where Value : Decodable, Value : Encodable {
        AsyncStream { continuation in
            continuation.yield(get(Value.self, forKey: key))
            continuation.finish()
        }
    }
}
