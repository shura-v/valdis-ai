import ComposableArchitecture
import Foundation
import XCTest
@testable import Valdis

@MainActor
final class ChatConversationFeatureTests: XCTestCase {
    func testSetActiveConversationStartsSessionAndHandlesConnection() async throws {
        let conversationID = UUID()
        let descriptor = ProviderDescriptor(
            id: UUID(),
            kind: .serverBacked,
            baseURL: "https://example.com",
            connectionType: .serverBacked
        )
        let capability = TestLlmCapability()
        let registry = SessionRegistry()

        let store = TestStore(initialState: ChatConversationFeature.State()) {
            ChatConversationFeature()
        } withDependencies: { dependencies in
            dependencies.chatSelection.llmProviderDescriptor = { descriptor }
            dependencies.chatSettings.setActiveConversationId = { _ in }
            dependencies.sessionRegistry = registry
            dependencies.llmCapabilityFactory = LlmCapabilityFactory { _ in capability }
            dependencies.sessionPolicy = SessionPolicy(eventBufferLimit: 8)
            dependencies.conversations.markActivity = { _, _ in }
            dependencies.conversations.updateState = { _, _ in }
            dependencies.messages.importMessages = { _ in }
            dependencies.messages.upsert = { _ in }
            dependencies.chatWorkflow.submit = { _, _ in }
            dependencies.chatWorkflow.cancelActive = { _, _ in }
            dependencies.chatWorkflow.registerTerminalEvent = { _ in }
            dependencies.chatWorkflow.requiresConnection = { _ in false }
            dependencies.chatSelection.llmSelection = { nil }
        }

        await store.send(ChatConversationFeature.Action.setActiveConversation(conversationID)) { state in
            state.activeConversationId = conversationID
            state.activeDescriptor = nil
            state.isSessionConnected = false
            state.mode = ChatConversationFeature.State.Mode.loading
            state.hasRequestedPrimarySync = false
        }

        await store.receive(
            ChatConversationFeature.Action._startSession(
                conversationId: conversationID,
                descriptor: descriptor,
                startup: nil
            )
        ) { state in
            state.activeDescriptor = descriptor
        }

        await capability.send(.connected)

        await store.receive(ChatConversationFeature.Action.sessionEvent(.connected)) { state in
            state.isSessionConnected = true
            state.mode = .idle
            state.hasRequestedPrimarySync = true
        }
        await store.receive(ChatConversationFeature.Action.delegate(.requestPrimarySync))
        await store.receive(ChatConversationFeature.Action.flushBufferedMessages)

        await capability.finish()
        await store.finish()
    }

    func testReselectErroredConversationRetriesBootstrap() async throws {
        let conversationID = UUID()
        let descriptor = ProviderDescriptor(
            id: UUID(),
            kind: .serverBacked,
            baseURL: "https://example.com",
            connectionType: .serverBacked
        )
        let capability = TestLlmCapability()
        let registry = SessionRegistry()

        let store = TestStore(
            initialState: ChatConversationFeature.State(
                mode: .error("Failed."),
                activeConversationId: conversationID,
                activeDescriptor: nil,
                bufferedMessages: [:],
                nextBufferedOrder: 0,
                isSessionConnected: false,
                hasRequestedPrimarySync: false
            )
        ) {
            ChatConversationFeature()
        } withDependencies: { dependencies in
            dependencies.chatSelection.llmProviderDescriptor = { descriptor }
            dependencies.chatSettings.setActiveConversationId = { _ in }
            dependencies.sessionRegistry = registry
            dependencies.llmCapabilityFactory = LlmCapabilityFactory { _ in capability }
            dependencies.sessionPolicy = SessionPolicy(eventBufferLimit: 8)
        }

        await store.send(ChatConversationFeature.Action.setActiveConversation(conversationID)) { state in
            state.activeConversationId = conversationID
            state.activeDescriptor = nil
            state.isSessionConnected = false
            state.mode = .loading
            state.hasRequestedPrimarySync = false
        }

        await store.receive(
            ChatConversationFeature.Action._startSession(
                conversationId: conversationID,
                descriptor: descriptor,
                startup: nil
            )
        ) { state in
            state.activeDescriptor = descriptor
        }

        await capability.finish()
        await store.finish()
    }

    func testSessionErrorResetsConnectionFlags() async {
        let conversationID = UUID()
        let descriptor = ProviderDescriptor(
            id: UUID(),
            kind: .serverBacked,
            baseURL: "https://example.com",
            connectionType: .serverBacked
        )
        let capability = TestLlmCapability()
        let registry = SessionRegistry()

        let store = TestStore(
            initialState: ChatConversationFeature.State(
                mode: .idle,
                activeConversationId: conversationID,
                activeDescriptor: descriptor,
                bufferedMessages: [:],
                nextBufferedOrder: 0,
                isSessionConnected: true,
                hasRequestedPrimarySync: true
            )
        ) {
            ChatConversationFeature()
        } withDependencies: { dependencies in
            dependencies.conversations.updateState = { _, _ in }
            dependencies.sessionRegistry = registry
            dependencies.llmCapabilityFactory = LlmCapabilityFactory { _ in capability }
            dependencies.sessionPolicy = SessionPolicy(eventBufferLimit: 8)
        }

        let payload = ServerBackedErrorEvent(message: "Failed")

        await store.send(ChatConversationFeature.Action.sessionEvent(.error(payload))) { state in
            state.isSessionConnected = false
            state.hasRequestedPrimarySync = false
            state.mode = .error("Failed.")
        }

        await store.finish()
    }

    func testSendTextCreatesConversationQueuesOperationAndFlushes() async throws {
        let descriptor = ProviderDescriptor(
            id: UUID(),
            kind: .serverBacked,
            baseURL: "https://example.com",
            connectionType: .serverBacked
        )
        let capability = TestLlmCapability()
        let registry = SessionRegistry()
        let conversationID = UUID()
        let messageID = UUID()
        let generatedUUIDs = LockedValue<[UUID]>([conversationID, messageID])
        let fixedDate = Date(timeIntervalSince1970: 1_700_000_000)
        let savedSnapshots = LockedValue<[MessageSnapshot]>([])
        let createdConversations = LockedValue<[(UUID, Date, ConversationState)]>([])
        let submittedEvents = LockedValue<[ProviderResponseCreateEvent]>([])
        let storedConversationStates = LockedValue<[(UUID, ConversationState)]>([])
        let activeConversationAssignments = LockedValue<[UUID?]>([])

        let store = TestStore(initialState: ChatConversationFeature.State()) {
            ChatConversationFeature()
        } withDependencies: { dependencies in
            dependencies.chatSelection.llmProviderDescriptor = { descriptor }
            dependencies.chatSelection.llmSelection = {
                RoleSelectionSnapshot<LLMParams>(
                    instanceId: UUID(),
                    resourceID: "test-model",
                    params: nil,
                    updatedAt: fixedDate
                )
            }
            dependencies.chatSettings.setActiveConversationId = { value in
                activeConversationAssignments.withValue { storage in
                    storage.append(value)
                }
            }
            dependencies.sessionRegistry = registry
            dependencies.llmCapabilityFactory = LlmCapabilityFactory { _ in capability }
            dependencies.sessionPolicy = SessionPolicy(eventBufferLimit: 8)
            dependencies.conversations.createWithId = { id, _, createdAt, state in
                createdConversations.withValue { storage in
                    storage.append((id, createdAt, state))
                }
            }
            dependencies.conversations.markActivity = { _, _ in }
            dependencies.conversations.updateState = { id, state in
                storedConversationStates.withValue { storage in
                    storage.append((id, state))
                }
            }
            dependencies.messages.upsert = { snapshot in
                savedSnapshots.withValue { storage in
                    storage.append(snapshot)
                }
            }
            dependencies.messages.importMessages = { _ in }
            dependencies.chatWorkflow.submit = { event, _ in
                submittedEvents.withValue { storage in
                    storage.append(event)
                }
            }
            dependencies.chatWorkflow.cancelActive = { _, _ in }
            dependencies.chatWorkflow.registerTerminalEvent = { _ in }
            dependencies.chatWorkflow.requiresConnection = { _ in false }
            dependencies.uuid = UUIDGenerator(generate: {
                generatedUUIDs.withValue { storage in
                    if storage.isEmpty {
                        return UUID()
                    }
                    return storage.removeFirst()
                }
            })
            let dateGenerator = DateGenerator { fixedDate }
            dependencies.date = dateGenerator
        }

        await store.send(ChatConversationFeature.Action.sendText(" Hello ")) { state in
            state.activeConversationId = conversationID
            state.activeDescriptor = nil
            state.isSessionConnected = false
            state.mode = .loading
            state.hasRequestedPrimarySync = false
            state.bufferedMessages = [
                messageID: .init(
                    id: messageID,
                    conversationId: conversationID,
                    payload: .init(text: "Hello", id: messageID),
                    order: 1,
                    createdAt: fixedDate
                )
            ]
            state.nextBufferedOrder = 1
        }

        await store.receive(
            ChatConversationFeature.Action._startSession(
                conversationId: conversationID,
                descriptor: descriptor,
                startup: .init(
                    queueOperations: [.create(id: conversationID, title: nil)],
                    recovery: .init(conversationId: conversationID)
                )
            )
        ) { state in
            state.activeDescriptor = descriptor
        }

        await store.receive(ChatConversationFeature.Action.flushBufferedMessages)

        let key = SessionKey(
            capability: .llm,
            providerID: descriptor.id,
            descriptor: descriptor
        )
        let sessionCreationCount = LockedValue<Int>(0)

        let operations = try await registry.withSession(
            key: key,
            create: {
                sessionCreationCount.withValue { count in
                    count += 1
                }
                let fallbackCapability = TestLlmCapability()
                return LlmSession(
                    descriptor: descriptor,
                    capability: fallbackCapability,
                    policy: SessionPolicy(eventBufferLimit: 8)
                )
            },
            onTeardown: { session in
                await session.teardown()
            }
        ) { session in
            await session.pendingConversationOperations()
        }

        XCTAssertEqual(operations, [])
        XCTAssertEqual(sessionCreationCount.get(), 0)
        XCTAssertEqual(activeConversationAssignments.get(), [conversationID])
        XCTAssertEqual(createdConversations.get().count, 1)
        XCTAssertEqual(createdConversations.get().first?.0, conversationID)
        XCTAssertEqual(savedSnapshots.get().map(\.id), [messageID])
        XCTAssertEqual(submittedEvents.get().count, 1)
        XCTAssertEqual(submittedEvents.get().first?.conversation_id, conversationID)
        let recordedConversationStates = storedConversationStates.get()
        XCTAssertEqual(recordedConversationStates.count, 3)
        XCTAssertEqual(
            recordedConversationStates.map { $0.0 },
            [conversationID, conversationID, conversationID]
        )
        XCTAssertEqual(
            recordedConversationStates.map { $0.1 },
            [.sending, .sending, .streaming]
        )

        await capability.finish()
        await store.finish()
    }

    func testFlushBufferedMessagesSkipsInactiveConversations() async {
        let activeConversation = UUID()
        let otherConversation = UUID()
        let activeMessageID = UUID()
        let otherMessageID = UUID()
        let submittedConversationIDs = LockedValue<[UUID]>([])
        let descriptor = ProviderDescriptor(
            id: UUID(),
            kind: .serverBacked,
            baseURL: "https://example.com",
            connectionType: .serverBacked
        )

        let activeBuffered = ChatConversationFeature.State.BufferedMessage(
            id: activeMessageID,
            conversationId: activeConversation,
            payload: .init(text: "Hi", id: activeMessageID),
            order: 1,
            createdAt: Date(timeIntervalSince1970: 1_700_200_000)
        )
        let otherBuffered = ChatConversationFeature.State.BufferedMessage(
            id: otherMessageID,
            conversationId: otherConversation,
            payload: .init(text: "There", id: otherMessageID),
            order: 2,
            createdAt: Date(timeIntervalSince1970: 1_700_200_100)
        )

        let store = TestStore(
            initialState: ChatConversationFeature.State(
                mode: .idle,
                activeConversationId: activeConversation,
                bufferedMessages: [
                    activeMessageID: activeBuffered,
                    otherMessageID: otherBuffered
                ],
                nextBufferedOrder: 2,
                isSessionConnected: false,
                hasRequestedPrimarySync: false
            )
        ) {
            ChatConversationFeature()
        } withDependencies: { dependencies in
            dependencies.chatWorkflow.requiresConnection = { _ in false }
            dependencies.chatWorkflow.cancelActive = { _, _ in }
            dependencies.chatWorkflow.registerTerminalEvent = { _ in }
            dependencies.chatWorkflow.submit = { event, _ in
                submittedConversationIDs.withValue { storage in
                    storage.append(event.conversation_id)
                }
            }
            dependencies.chatSelection.llmSelection = { nil }
            dependencies.chatSelection.llmProviderDescriptor = { descriptor }
            dependencies.conversations.updateState = { _, _ in }
        }

        await store.send(ChatConversationFeature.Action.flushBufferedMessages)
        await store.finish()

        XCTAssertEqual(submittedConversationIDs.get(), [activeConversation])
    }

    func testRequestHistoryDoesNotTriggerFlush() async {
        let store = TestStore(initialState: ChatConversationFeature.State()) {
            ChatConversationFeature()
        }

        await store.send(ChatConversationFeature.Action.requestHistory(shouldFlush: true))
        await store.send(ChatConversationFeature.Action.requestHistory(shouldFlush: false))
        await store.finish()
    }

    func testSessionMessageCreatedRemovesBufferedAndImports() async throws {
        let messageID = UUID()
        let conversationID = UUID()
        let imported = LockedValue<[MessageDTO]>([])
        let markedActivity = LockedValue<[(UUID, Date)]>([])
        let fixedDate = Date(timeIntervalSince1970: 1_700_100_000)

        let initialBuffered = ChatConversationFeature.State.BufferedMessage(
            id: messageID,
            conversationId: conversationID,
            payload: .init(text: "Hello", id: messageID),
            order: 1,
            createdAt: fixedDate
        )

        let store = TestStore(
            initialState: ChatConversationFeature.State(
                mode: .loading,
                activeConversationId: conversationID,
                bufferedMessages: [messageID: initialBuffered]
            )
        ) {
            ChatConversationFeature()
        } withDependencies: { dependencies in
            dependencies.messages.importMessages = { dtos in
                imported.withValue { storage in
                    storage.append(contentsOf: dtos)
                }
            }
            dependencies.messages.upsert = { _ in }
            dependencies.conversations.markActivity = { id, date in
                markedActivity.withValue { storage in
                    storage.append((id, date))
                }
            }
            dependencies.conversations.updateState = { _, _ in }
            dependencies.chatWorkflow.submit = { _, _ in }
            dependencies.chatWorkflow.cancelActive = { _, _ in }
            dependencies.chatWorkflow.registerTerminalEvent = { _ in }
            dependencies.chatWorkflow.requiresConnection = { _ in false }
            dependencies.chatSelection.llmProviderDescriptor = { nil }
            dependencies.chatSelection.llmSelection = { nil }
            dependencies.chatSettings.setActiveConversationId = { _ in }
        }

        let event = ServerBackedLLMMessageCreatedEvent(
            conversationID: conversationID,
            messageID: messageID,
            seq: 1,
            role: .assistant,
            text: "Response",
            createdAt: fixedDate,
            updatedAt: fixedDate,
            isDeleted: false
        )

        await store.send(ChatConversationFeature.Action.sessionEvent(.messageCreated(event))) { state in
            state.bufferedMessages = [:]
            state.mode = .idle
        }

        XCTAssertEqual(imported.get().count, 1)
        XCTAssertEqual(imported.get().first?.id, messageID)
        XCTAssertEqual(markedActivity.get().count, 1)
        XCTAssertEqual(markedActivity.get().first?.0, conversationID)
    }

    func testResponseCancelledRegistersTerminalEvent() async {
        let conversationID = UUID()
        let responseID = UUID()
        let recordedEvents = LockedValue<[LlmSessionEvent]>([])

        let store = TestStore(
            initialState: ChatConversationFeature.State(
                mode: .idle,
                activeConversationId: conversationID,
                isSessionConnected: true
            )
        ) {
            ChatConversationFeature()
        } withDependencies: { dependencies in
            dependencies.chatWorkflow.registerTerminalEvent = { event in
                recordedEvents.withValue { storage in
                    storage.append(event)
                }
            }
            dependencies.chatWorkflow.requiresConnection = { _ in false }
            dependencies.chatWorkflow.cancelActive = { _, _ in }
            dependencies.chatWorkflow.submit = { _, _ in }
            dependencies.conversations.updateState = { _, _ in }
        }

        let payload = ServerBackedLLMResponseCancelledEvent(
            conversationID: conversationID,
            responseID: responseID,
            updatedAt: Date()
        )

        await store.send(.sessionEvent(.responseCancelled(payload)))

        XCTAssertEqual(store.state.mode, .idle)

        await store.finish()

        let events = recordedEvents.get()
        XCTAssertEqual(events, [.responseCancelled(payload)])
    }
}

private actor TestLlmCapability: LlmCapability {
    nonisolated var modelProvisioning: ModelProvisioning? { nil }
    nonisolated var conversationsFacet: LlmConversationsFacet? { conversationsFacetStorage }
    private let stream: AsyncStream<LlmSessionEvent>
    private let continuation: AsyncStream<LlmSessionEvent>.Continuation
    private let conversationsFacetStorage: LlmConversationsFacet?

    init(conversationsFacet: LlmConversationsFacet? = NoopConversationsFacet()) {
        let pair = AsyncStream<LlmSessionEvent>.makeStream(bufferingPolicy: .unbounded)
        stream = pair.stream
        continuation = pair.continuation
        conversationsFacetStorage = conversationsFacet
    }

    func listModels(_ request: LlmModelListRequest) async throws {
        _ = request
    }

    func createResponse(_ request: LlmInferenceRequest) async throws {
        _ = request
    }

    func cancelResponse(_ cancellation: LlmResponseCancellation) async throws {
        _ = cancellation
    }

    nonisolated func events() -> AsyncStream<LlmSessionEvent> { stream }

    func send(_ event: LlmSessionEvent) {
        continuation.yield(event)
    }

    func finish() {
        continuation.finish()
    }
}

private final class LockedValue<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value

    init(_ value: Value) {
        self.value = value
    }

    func withValue<T>(_ operation: (inout Value) -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return operation(&value)
    }

    func get() -> Value {
        lock.lock()
        let snapshot = value
        lock.unlock()
        return snapshot
    }
}
