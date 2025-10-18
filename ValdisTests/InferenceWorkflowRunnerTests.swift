import XCTest
@testable import Valdis
import SwiftData
import Vapor

final class InferenceWorkflowRunnerTests: XCTestCase {
    private let runner = InferenceWorkflowRunner()

    func testCreatesPlaceholderConversationWhenMissing() async throws {
        let conversationId = UUID()
        let conversationRepo = TestConversationRepo()
        let messageRepo = TestMessageRepo()
        let inferenceStore = TestInferenceStore()
        let eventEmitter = TestEventEmitter()
        let provider = TestProvider(mode: .success("ok"))
        let context = try await makeContext(
            conversationRepo: conversationRepo,
            messageRepo: messageRepo,
            inferenceStore: inferenceStore,
            eventEmitter: eventEmitter,
            now: Date(timeIntervalSince1970: 0)
        )

        let event = ProviderResponseCreateEvent(
            conversation_id: conversationId,
            messages: [ProviderResponseCreateEvent.Message(text: "Hello", id: UUID())],
            model: "test-model",
            params: nil
        )

        await runner.handleProviderResponseCreate(
            event: event,
            connectionId: UUID(),
            provider: provider,
            context: context
        )

        await inferenceStore.waitForAllTasks()

        let created = await conversationRepo.createdPlaceholders
        XCTAssertEqual(created.count, 1)
        XCTAssertEqual(created.first?.id, conversationId)
        let errors = await eventEmitter.errors
        XCTAssertTrue(errors.isEmpty)
        XCTAssertEqual(provider.callArguments.count, 1)
    }

    func testPersistsNewMessagesAndEmitsCreated() async throws {
        let conversationId = UUID()
        let existingMessageId = UUID()
        let conversationRepo = TestConversationRepo()
        await conversationRepo.store(
            ConversationSnapshot(
                id: conversationId,
                title: nil,
                createdAt: Date(),
                lastActivityAt: Date(),
                state: .idle
            )
        )
        let messageRepo = TestMessageRepo(preloaded: [
            existingMessageId: MessageSnapshot(
                id: existingMessageId,
                conversationId: conversationId,
                seq: 0,
                role: .user,
                text: "Existing",
                createdAt: Date(),
                updatedAt: Date()
            )
        ])
        let inferenceStore = TestInferenceStore()
        let eventEmitter = TestEventEmitter()
        let provider = TestProvider(mode: .success("ok"))
        let context = try await makeContext(
            conversationRepo: conversationRepo,
            messageRepo: messageRepo,
            inferenceStore: inferenceStore,
            eventEmitter: eventEmitter
        )

        let event = ProviderResponseCreateEvent(
            conversation_id: conversationId,
            messages: [
                .init(text: "New Message", id: UUID()),
                .init(text: "Duplicate", id: existingMessageId)
            ],
            model: "test-model",
            params: nil
        )

        await runner.handleProviderResponseCreate(
            event: event,
            connectionId: UUID(),
            provider: provider,
            context: context
        )
        await inferenceStore.waitForAllTasks()

        let inserted = await messageRepo.insertedMessages
        XCTAssertEqual(inserted.count, 2) // new message + assistant reply
        XCTAssertEqual(inserted.filter { $0.role == .user }.count, 1)
        XCTAssertEqual(inserted.filter { $0.role == .assistant }.count, 1)
        let createdEvents = await eventEmitter.createdMessages
        XCTAssertEqual(createdEvents.filter { $0.role == .user }.count, 1)
        let ignored = await eventEmitter.ignoredMessageIds
        XCTAssertEqual(ignored.count, 1)
        XCTAssertEqual(ignored.first, existingMessageId)
        let marks = await conversationRepo.activityMarks
        XCTAssertEqual(marks.count, 1)
    }

    func testCancelsExistingInferenceBeforeStartingNew() async throws {
        let conversationId = UUID()
        let conversationRepo = TestConversationRepo()
        await conversationRepo.store(
            ConversationSnapshot(
                id: conversationId,
                title: nil,
                createdAt: Date(),
                lastActivityAt: Date(),
                state: .idle
            )
        )
        let messageRepo = TestMessageRepo()
        let inferenceStore = TestInferenceStore(active: [conversationId: UUID()])
        let eventEmitter = TestEventEmitter()
        let provider = TestProvider(mode: .success("ok"))
        let context = try await makeContext(
            conversationRepo: conversationRepo,
            messageRepo: messageRepo,
            inferenceStore: inferenceStore,
            eventEmitter: eventEmitter
        )

        let event = ProviderResponseCreateEvent(
            conversation_id: conversationId,
            messages: [.init(text: "New", id: UUID())],
            model: "test-model",
            params: nil
        )

        await runner.handleProviderResponseCreate(
            event: event,
            connectionId: UUID(),
            provider: provider,
            context: context
        )
        await inferenceStore.waitForAllTasks()

        let cancels = await inferenceStore.cancelCalls
        XCTAssertEqual(cancels, [conversationId])
        XCTAssertEqual(provider.callArguments.count, 1)
    }

    func testInferenceSuccessTransitionsConversationState() async throws {
        let conversationId = UUID()
        let conversationRepo = TestConversationRepo()
        await conversationRepo.store(
            ConversationSnapshot(
                id: conversationId,
                title: nil,
                createdAt: Date(),
                lastActivityAt: Date(),
                state: .idle
            )
        )
        let messageRepo = TestMessageRepo()
        let inferenceStore = TestInferenceStore()
        let eventEmitter = TestEventEmitter()
        let provider = TestProvider(mode: .success("Assistant Reply"))
        let context = try await makeContext(
            conversationRepo: conversationRepo,
            messageRepo: messageRepo,
            inferenceStore: inferenceStore,
            eventEmitter: eventEmitter
        )

        let event = ProviderResponseCreateEvent(
            conversation_id: conversationId,
            messages: [.init(text: "Prompt", id: UUID())],
            model: "test-model",
            params: nil
        )

        await runner.handleProviderResponseCreate(
            event: event,
            connectionId: UUID(),
            provider: provider,
            context: context
        )
        await inferenceStore.waitForAllTasks()

        let stateUpdates = await conversationRepo.stateUpdates
        XCTAssertTrue(stateUpdates.contains { $0.state == .streaming })
        XCTAssertTrue(stateUpdates.contains { $0.state == .idle })
        let stateEvents = await eventEmitter.stateChanges
        let states = stateEvents.map { $0.state }
        XCTAssertTrue(states.contains(.streaming))
        XCTAssertTrue(states.contains(.idle))
        let clearCalls = await inferenceStore.clearCalls
        XCTAssertEqual(clearCalls.map { $0.conversationId }, [conversationId])
        XCTAssertEqual(provider.callArguments.count, 1)
    }

    func testInferenceFailureTransitionsToError() async throws {
        struct TestError: Error {}
        let conversationId = UUID()
        let conversationRepo = TestConversationRepo()
        await conversationRepo.store(
            ConversationSnapshot(
                id: conversationId,
                title: nil,
                createdAt: Date(),
                lastActivityAt: Date(),
                state: .idle
            )
        )
        let messageRepo = TestMessageRepo()
        let inferenceStore = TestInferenceStore()
        let eventEmitter = TestEventEmitter()
        let provider = TestProvider(mode: .failure(TestError()))
        let context = try await makeContext(
            conversationRepo: conversationRepo,
            messageRepo: messageRepo,
            inferenceStore: inferenceStore,
            eventEmitter: eventEmitter
        )

        let event = ProviderResponseCreateEvent(
            conversation_id: conversationId,
            messages: [.init(text: "Prompt", id: UUID())],
            model: "test-model",
            params: nil
        )

        await runner.handleProviderResponseCreate(
            event: event,
            connectionId: UUID(),
            provider: provider,
            context: context
        )
        await inferenceStore.waitForAllTasks()

        let stateUpdates = await conversationRepo.stateUpdates
        XCTAssertTrue(stateUpdates.contains { $0.state == .error("TestProvider error") })
        let states = (await eventEmitter.stateChanges).map { $0.state }
        XCTAssertTrue(states.contains(.error("TestProvider error")))
        let clearCalls = await inferenceStore.clearCalls
        XCTAssertEqual(clearCalls.map { $0.conversationId }, [conversationId])
        let inserted = await messageRepo.insertedMessages
        XCTAssertEqual(inserted.filter { $0.role == .assistant }.count, 0)
        XCTAssertEqual(provider.callArguments.count, 1)
    }

    // MARK: - Helpers

    private func makeContext(
        conversationRepo: TestConversationRepo,
        messageRepo: TestMessageRepo,
        inferenceStore: TestInferenceStore,
        eventEmitter: TestEventEmitter,
        now: Date = Date()
    ) async throws -> LLMProviderRealtimeContext {
        let configuration = ModelConfiguration(isStoredInMemoryOnly: true)
        let container = try ModelContainer(
            for: Conversation.self,
            Message.self,
            ProviderInstance.self,
            RoleSelection.self,
            LastInstance.self,
            LastResource.self,
            InstallableResource.self,
            configurations: configuration
        )
        let settings = await MainActor.run { AppSettings(defaults: UserDefaultsService(suiteName: "InferenceWorkflowRunnerTests")) }
        let deps = AppDependencies(container: container, appSettings: settings)
        let graphRunner = GraphRunner(deps: deps, selection: SelectionContext())
        var uuidSequence = makeUUIDSequence()
        let uuidGenerator = UUIDGenerator { uuidSequence.removeFirst() }
        var currentNow = now
        let dateProvider = DateProvider {
            defer { currentNow = currentNow.addingTimeInterval(0.5) }
            return currentNow
        }
        return LLMProviderRealtimeContext(
            conversationRepo: conversationRepo,
            messageRepo: messageRepo,
            inferenceStore: inferenceStore,
            graphRunner: graphRunner,
            uuidGenerator: uuidGenerator,
            dateProvider: dateProvider,
            eventEmitter: eventEmitter
        )
    }

    private func makeUUIDSequence() -> [UUID] {
        [
            UUID(uuidString: "00000000-0000-0000-0000-000000000001")!,
            UUID(uuidString: "00000000-0000-0000-0000-000000000002")!,
            UUID(uuidString: "00000000-0000-0000-0000-000000000003")!,
            UUID(uuidString: "00000000-0000-0000-0000-000000000004")!,
            UUID(uuidString: "00000000-0000-0000-0000-000000000005")!,
            UUID(uuidString: "00000000-0000-0000-0000-000000000006")!
        ]
    }
}

// MARK: - Test Doubles

actor TestConversationRepo {
    private(set) var createdPlaceholders: [ConversationSnapshot] = []
    private(set) var stateUpdates: [(id: UUID, state: ConversationState)] = []
    private(set) var activityMarks: [(id: UUID, date: Date)] = []
    private var conversations: [UUID: ConversationSnapshot] = [:]

    func snapshot(_ id: UUID) async throws -> ConversationSnapshot? {
        conversations[id]
    }

    func create(id: UUID, title: String? = nil, createdAt: Date = Date(), state: ConversationState = .idle) async throws {
        let snapshot = ConversationSnapshot(
            id: id,
            title: title,
            createdAt: createdAt,
            lastActivityAt: createdAt,
            state: state
        )
        createdPlaceholders.append(snapshot)
        conversations[id] = snapshot
    }

    func markActivity(conversationId: UUID, at date: Date) async throws {
        activityMarks.append((conversationId, date))
        if let existing = conversations[conversationId] {
            conversations[conversationId] = ConversationSnapshot(
                id: existing.id,
                title: existing.title,
                createdAt: existing.createdAt,
                lastActivityAt: date,
                state: existing.state
            )
        }
    }

    func updateState(conversationId: UUID, state: ConversationState) async throws {
        stateUpdates.append((conversationId, state))
        if let existing = conversations[conversationId] {
            conversations[conversationId] = ConversationSnapshot(
                id: existing.id,
                title: existing.title,
                createdAt: existing.createdAt,
                lastActivityAt: existing.lastActivityAt,
                state: state
            )
        }
    }

    func store(_ snapshot: ConversationSnapshot) async {
        conversations[snapshot.id] = snapshot
    }
}

actor TestMessageRepo {
    private var store: [UUID: MessageSnapshot]
    private(set) var insertedMessages: [MessageSnapshot] = []

    init(preloaded: [UUID: MessageSnapshot] = [:]) {
        self.store = preloaded
    }

    func getSnapshot(_ id: UUID) throws -> MessageSnapshot? {
        store[id]
    }

    func insert(_ value: MessageSnapshot) async throws {
        store[value.id] = value
        insertedMessages.append(value)
    }
}

actor TestInferenceStore {
    private var active: [UUID: UUID]
    private var tasks: [UUID: Task<Void, Never>] = [:]
    private(set) var cancelCalls: [UUID] = []
    private(set) var clearCalls: [(conversationId: UUID, inferenceId: UUID)] = []

    init(active: [UUID: UUID] = [:]) {
        self.active = active
    }

    func hasActiveInference(for conversationId: UUID) -> Bool {
        active[conversationId] != nil
    }

    func cancel(conversationId: UUID) {
        cancelCalls.append(conversationId)
        if let task = tasks[conversationId] {
            task.cancel()
        }
        active.removeValue(forKey: conversationId)
        tasks.removeValue(forKey: conversationId)
    }

    func setActive(conversationId: UUID, inferenceId: UUID) {
        active[conversationId] = inferenceId
    }

    func attachTask(conversationId: UUID, inferenceId: UUID, task: Task<Void, Never>) {
        tasks[conversationId] = task
    }

    func matches(conversationId: UUID, inferenceId: UUID) -> Bool {
        active[conversationId] == inferenceId
    }

    @discardableResult
    func clear(conversationId: UUID, inferenceId: UUID) -> Bool {
        clearCalls.append((conversationId, inferenceId))
        if let current = active[conversationId], current == inferenceId {
            active.removeValue(forKey: conversationId)
            tasks.removeValue(forKey: conversationId)
            return true
        }
        return false
    }

    func waitForAllTasks() async {
        let currentTasks = Array(tasks.values)
        for task in currentTasks {
            await task.value
        }
    }
}

actor TestEventEmitter: RealtimeEventEmitting {
    private(set) var ignoredMessageIds: [UUID] = []
    private(set) var createdMessages: [MessageDTO] = []
    private(set) var stateChanges: [ConversationDTO] = []
    private(set) var errors: [(String, [String: String])] = []

    func sendConversationMessageIgnored(id: UUID, connectionId: UUID) async {
        ignoredMessageIds.append(id)
    }

    func sendConversationMessageCreated(
        _ dto: MessageDTO,
        conversationId: UUID,
        initiating: UUID?
    ) async throws {
        createdMessages.append(dto)
    }

    func sendConversationMessageUpdated(
        _ dto: MessageDTO,
        conversationId: UUID,
        initiating: UUID?
    ) async throws {}

    func sendConversationStateChanged(
        _ dto: ConversationDTO,
        excluding: UUID?
    ) async {
        stateChanges.append(dto)
    }

    func broadcastToAllConnections(
        _ event: RealtimeEvent,
        excluding: UUID?
    ) async {}

    func sendError(
        msg: String,
        ws: WebSocket?,
        connectionId: UUID?,
        details: [String: String]
    ) async {
        errors.append((msg, details))
    }
}

final class TestProvider: InferenceWorkflowProvider, @unchecked Sendable {
    enum Mode {
        case success(String)
        case failure(Error)
    }

    private let mode: Mode
    private(set) var callArguments: [(conversationId: UUID, inferenceId: UUID)] = []

    init(mode: Mode) {
        self.mode = mode
    }

    func runInference(
        conversationId: UUID,
        inferenceId: UUID,
        model: String,
        params: LLMParams?,
        context: LLMProviderRealtimeContext
    ) async throws -> String {
        callArguments.append((conversationId, inferenceId))
        switch mode {
        case .success(let text):
            return text
        case .failure(let error):
            throw error
        }
    }

    func failureMessage(for error: Error) -> String {
        "TestProvider error"
    }
}
