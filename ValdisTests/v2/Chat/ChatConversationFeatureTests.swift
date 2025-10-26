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
            dependencies.chatWorkflow.submit = { _ in }
            dependencies.chatWorkflow.requiresConnection = { false }
            dependencies.chatSelection.llmSelection = { nil }
        }

        await store.send(.setActiveConversation(conversationID)) { state in
            state.activeConversationId = conversationID
            state.activeDescriptor = nil
            state.isSessionConnected = false
            state.mode = .loading
            state.hasRequestedPrimarySync = false
        }

        await store.receive(._startSession(conversationId: conversationID, descriptor: descriptor)) { state in
            state.activeDescriptor = descriptor
        }

        await capability.send(.connected)

        await store.receive(.sessionEvent(.connected)) { state in
            state.isSessionConnected = true
            state.mode = .idle
            state.hasRequestedPrimarySync = true
        }
        await store.receive(.flushBufferedMessages)

        await capability.finish()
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
        let generatedUUIDs = [conversationID, messageID]
        var uuidIterator = generatedUUIDs.makeIterator()
        let fixedDate = Date(timeIntervalSince1970: 1_700_000_000)
        var savedSnapshots: [MessageSnapshot] = []
        var createdConversations: [(UUID, Date, ConversationState)] = []
        var submittedEvents: [ProviderResponseCreateEvent] = []
        var storedConversationStates: [(UUID, ConversationState)] = []
        var activeConversationAssignments: [UUID?] = []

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
                activeConversationAssignments.append(value)
            }
            dependencies.sessionRegistry = registry
            dependencies.llmCapabilityFactory = LlmCapabilityFactory { _ in capability }
            dependencies.sessionPolicy = SessionPolicy(eventBufferLimit: 8)
            dependencies.conversations.createWithId = { id, _, createdAt, state in
                createdConversations.append((id, createdAt, state))
            }
            dependencies.conversations.markActivity = { _, _ in }
            dependencies.conversations.updateState = { id, state in
                storedConversationStates.append((id, state))
            }
            dependencies.messages.upsert = { snapshot in
                savedSnapshots.append(snapshot)
            }
            dependencies.messages.importMessages = { _ in }
            dependencies.chatWorkflow.submit = { event in
                submittedEvents.append(event)
            }
            dependencies.chatWorkflow.requiresConnection = { false }
            dependencies.uuid = { uuidIterator.next() ?? UUID() }
            dependencies.date = { fixedDate }
        }

        await store.send(.sendText(" Hello ")) { state in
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

        await store.receive(._startSession(conversationId: conversationID, descriptor: descriptor)) { state in
            state.activeDescriptor = descriptor
        }

        await store.receive(.flushBufferedMessages)

        let key = SessionKey(
            capability: .llm,
            providerID: descriptor.id,
            descriptor: descriptor
        )
        let operations = try await registry.withSession(
            key: key,
            create: {
                let capability = try await LlmCapabilityFactory { _ in capability }.make(descriptor)
                return LlmSession(
                    descriptor: descriptor,
                    capability: capability,
                    policy: SessionPolicy(eventBufferLimit: 8)
                )
            },
            onTeardown: { session in
                await session.teardown()
            }
        ) { session in
            await session.pendingConversationOperations()
        }

        XCTAssertEqual(operations, [.create(id: conversationID, title: nil)])
        XCTAssertEqual(activeConversationAssignments, [conversationID])
        XCTAssertEqual(createdConversations.count, 1)
        XCTAssertEqual(createdConversations.first?.0, conversationID)
        XCTAssertEqual(savedSnapshots.map(\.id), [messageID])
        XCTAssertEqual(submittedEvents.count, 1)
        XCTAssertEqual(submittedEvents.first?.conversation_id, conversationID)

        await capability.finish()
        await store.finish()
    }

    func testRequestHistoryWithFlushSendsFlushBufferedMessages() async {
        let store = TestStore(initialState: ChatConversationFeature.State()) {
            ChatConversationFeature()
        }

        await store.send(.requestHistory(shouldFlush: true))
        await store.receive(.flushBufferedMessages)
        await store.finish()
    }

    func testRequestHistoryWithoutFlushDoesNotTriggerFlush() async {
        let store = TestStore(initialState: ChatConversationFeature.State()) {
            ChatConversationFeature()
        }

        await store.send(.requestHistory(shouldFlush: false))
        await store.finish()
    }

    func testSessionMessageCreatedRemovesBufferedAndImports() async throws {
        let messageID = UUID()
        let conversationID = UUID()
        var imported: [MessageDTO] = []
        var markedActivity: [(UUID, Date)] = []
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
                imported.append(contentsOf: dtos)
            }
            dependencies.messages.upsert = { _ in }
            dependencies.conversations.markActivity = { id, date in
                markedActivity.append((id, date))
            }
            dependencies.conversations.updateState = { _, _ in }
            dependencies.chatWorkflow.submit = { _ in }
            dependencies.chatWorkflow.requiresConnection = { false }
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

        await store.send(.sessionEvent(.messageCreated(event))) { state in
            state.bufferedMessages = [:]
            state.mode = .idle
        }

        XCTAssertEqual(imported.count, 1)
        XCTAssertEqual(imported.first?.id, messageID)
        XCTAssertEqual(markedActivity.count, 1)
        XCTAssertEqual(markedActivity.first?.0, conversationID)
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
