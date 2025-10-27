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
        }

        store.dependencies.chatSelection.llmProviderDescriptor = { descriptor }
        store.dependencies.chatSettings.setActiveConversationId = { _ in }
        store.dependencies.sessionRegistry = registry
        store.dependencies.llmCapabilityFactory = LlmCapabilityFactory { _ in capability }
        store.dependencies.sessionPolicy = SessionPolicy(eventBufferLimit: 8)
        store.dependencies.conversations.markActivity = { _, _ in }
        store.dependencies.conversations.updateState = { _, _ in }
        store.dependencies.messages.importMessages = { _ in }
        store.dependencies.messages.upsert = { _ in }
        store.dependencies.chatWorkflow.submit = { _, _ in }
        store.dependencies.chatWorkflow.cancelActive = { _, _ in }
        store.dependencies.chatWorkflow.registerTerminalEvent = { _ in }
        store.dependencies.chatWorkflow.requiresConnection = { _ in false }
        store.dependencies.chatSelection.llmSelection = { nil }

        await store.send(.setActiveConversation(conversationID)) { state in
            state.activeConversationId = conversationID
            state.activeDescriptor = nil
            state.isSessionConnected = false
            state.mode = .loading
            state.hasRequestedPrimarySync = false
        }

        await store.receive(
            ._startSession(
                conversationId: conversationID,
                descriptor: descriptor,
                startup: nil
            )
        ) { state in
            state.activeDescriptor = descriptor
        }

        await capability.send(.connected)

        await store.receive(.sessionEvent(.connected)) { state in
            state.isSessionConnected = true
            state.mode = .idle
            state.hasRequestedPrimarySync = true
        }
        await store.receive(.delegate(.requestPrimarySync))
        await store.receive(.flushBufferedMessages) { state in
            state.isFlushInFlight = true
        }

        await capability.finish()
        await store.finish()
    }

    func testSwitchingConversationDoesNotTriggerPrimarySyncWhenDescriptorMatches() async throws {
        let initialConversationID = UUID()
        let nextConversationID = UUID()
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
                activeConversationId: initialConversationID,
                activeDescriptor: descriptor,
                bufferedMessages: [:],
                nextBufferedOrder: 0,
                isSessionConnected: true,
                hasRequestedPrimarySync: true
            )
        ) {
            ChatConversationFeature()
        }

        store.dependencies.chatSelection.llmProviderDescriptor = { descriptor }
        store.dependencies.chatSelection.llmSelection = { nil }
        store.dependencies.chatSettings.setActiveConversationId = { _ in }
        store.dependencies.sessionRegistry = registry
        store.dependencies.llmCapabilityFactory = LlmCapabilityFactory { _ in capability }
        store.dependencies.sessionPolicy = SessionPolicy(eventBufferLimit: 8)
        store.dependencies.conversations.updateState = { _, _ in }
        store.dependencies.conversations.markActivity = { _, _ in }
        store.dependencies.messages.importMessages = { _ in }
        store.dependencies.messages.upsert = { _ in }
        store.dependencies.chatWorkflow.submit = { _, _ in }
        store.dependencies.chatWorkflow.cancelActive = { _, _ in }
        store.dependencies.chatWorkflow.registerTerminalEvent = { _ in }
        store.dependencies.chatWorkflow.requiresConnection = { _ in false }

        await store.send(.setActiveConversation(nextConversationID)) { state in
            state.activeConversationId = nextConversationID
            state.isSessionConnected = false
            state.mode = .loading
            state.isFlushInFlight = false
            state.activeDescriptor = descriptor
            state.hasRequestedPrimarySync = true
        }

        await store.receive(
            ._startSession(
                conversationId: nextConversationID,
                descriptor: descriptor,
                startup: nil
            )
        ) { state in
            state.activeDescriptor = descriptor
            state.hasRequestedPrimarySync = true
        }

        await capability.send(.connected)

        await store.receive(.sessionEvent(.connected)) { state in
            state.isSessionConnected = true
            state.mode = .idle
            state.hasRequestedPrimarySync = true
        }
        await store.receive(.flushBufferedMessages) { state in
            state.isFlushInFlight = true
        }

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
        }

        store.dependencies.chatSelection.llmProviderDescriptor = { descriptor }
        store.dependencies.chatSettings.setActiveConversationId = { _ in }
        store.dependencies.sessionRegistry = registry
        store.dependencies.llmCapabilityFactory = LlmCapabilityFactory { _ in capability }
        store.dependencies.sessionPolicy = SessionPolicy(eventBufferLimit: 8)

        await store.send(.setActiveConversation(conversationID)) { state in
            state.activeConversationId = conversationID
            state.activeDescriptor = nil
            state.isSessionConnected = false
            state.mode = .loading
            state.hasRequestedPrimarySync = false
        }

        await store.receive(
            ._startSession(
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
        }

        store.dependencies.conversations.updateState = { _, _ in }
        store.dependencies.sessionRegistry = registry
        store.dependencies.llmCapabilityFactory = LlmCapabilityFactory { _ in capability }
        store.dependencies.sessionPolicy = SessionPolicy(eventBufferLimit: 8)

        let payload = ServerBackedErrorEvent(message: "Failed")

        await store.send(.sessionEvent(.error(payload))) { state in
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
        }

        store.dependencies.chatSelection.llmProviderDescriptor = { descriptor }
        store.dependencies.chatSelection.llmSelection = {
            RoleSelectionSnapshot<LLMParams>(
                instanceId: UUID(),
                resourceID: "test-model",
                params: nil,
                updatedAt: fixedDate
            )
        }
        store.dependencies.chatSettings.setActiveConversationId = { value in
            activeConversationAssignments.withValue { storage in
                storage.append(value)
            }
        }
        store.dependencies.sessionRegistry = registry
        store.dependencies.llmCapabilityFactory = LlmCapabilityFactory { _ in capability }
        store.dependencies.sessionPolicy = SessionPolicy(eventBufferLimit: 8)
        store.dependencies.conversations.createWithId = { id, _, createdAt, state in
            createdConversations.withValue { storage in
                storage.append((id, createdAt, state))
            }
        }
        store.dependencies.conversations.markActivity = { _, _ in }
        store.dependencies.conversations.updateState = { id, state in
            storedConversationStates.withValue { storage in
                storage.append((id, state))
            }
        }
        store.dependencies.messages.upsert = { snapshot in
            savedSnapshots.withValue { storage in
                storage.append(snapshot)
            }
        }
        store.dependencies.messages.importMessages = { _ in }
        store.dependencies.chatWorkflow.submit = { event, _ in
            submittedEvents.withValue { storage in
                storage.append(event)
            }
        }
        store.dependencies.chatWorkflow.cancelActive = { _, _ in }
        store.dependencies.chatWorkflow.registerTerminalEvent = { _ in }
        store.dependencies.chatWorkflow.requiresConnection = { _ in false }
        store.dependencies.uuid = IdGenerator {
            generatedUUIDs.withValue { storage in
                if storage.isEmpty {
                    return UUID()
                }
                return storage.removeFirst()
            }
        }
        let dateGenerator = DateGenerator { fixedDate }
        store.dependencies.date = dateGenerator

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

        await store.receive(
            ._startSession(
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

        await store.receive(.flushBufferedMessages) { state in
            state.isFlushInFlight = true
        }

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
        }

        store.dependencies.chatWorkflow.requiresConnection = { _ in false }
        store.dependencies.chatWorkflow.cancelActive = { _, _ in }
        store.dependencies.chatWorkflow.registerTerminalEvent = { _ in }
        store.dependencies.chatWorkflow.submit = { event, _ in
            submittedConversationIDs.withValue { storage in
                storage.append(event.conversation_id)
            }
        }
        store.dependencies.chatSelection.llmSelection = { nil }
        store.dependencies.chatSelection.llmProviderDescriptor = { descriptor }
        store.dependencies.conversations.updateState = { _, _ in }

        await store.send(.flushBufferedMessages) { state in
            state.isFlushInFlight = true
        }
        await store.finish()

        XCTAssertEqual(submittedConversationIDs.get(), [activeConversation])
    }

    func testRequestHistoryDoesNotTriggerFlush() async {
        let store = TestStore(initialState: ChatConversationFeature.State()) {
            ChatConversationFeature()
        }

        await store.send(.requestHistory(shouldFlush: true))
        await store.send(.requestHistory(shouldFlush: false))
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
        }

        store.dependencies.messages.importMessages = { dtos in
            imported.withValue { storage in
                storage.append(contentsOf: dtos)
            }
        }
        store.dependencies.messages.upsert = { _ in }
        store.dependencies.conversations.markActivity = { id, date in
            markedActivity.withValue { storage in
                storage.append((id, date))
            }
        }
        store.dependencies.conversations.updateState = { _, _ in }
        store.dependencies.chatWorkflow.submit = { _, _ in }
        store.dependencies.chatWorkflow.cancelActive = { _, _ in }
        store.dependencies.chatWorkflow.registerTerminalEvent = { _ in }
        store.dependencies.chatWorkflow.requiresConnection = { _ in false }
        store.dependencies.chatSelection.llmProviderDescriptor = { nil }
        store.dependencies.chatSelection.llmSelection = { nil }
        store.dependencies.chatSettings.setActiveConversationId = { _ in }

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
        }

        store.dependencies.chatWorkflow.registerTerminalEvent = { event in
            recordedEvents.withValue { storage in
                storage.append(event)
            }
        }
        store.dependencies.chatWorkflow.requiresConnection = { _ in false }
        store.dependencies.chatWorkflow.cancelActive = { _, _ in }
        store.dependencies.chatWorkflow.submit = { _, _ in }
        store.dependencies.conversations.updateState = { _, _ in }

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

    func testLocalHttpConversationCompletesStreaming() async throws {
        let providerID = UUID(uuidString: "00000000-0000-0000-0000-0000000000AA")!
        let conversationID = UUID(uuidString: "00000000-0000-0000-0000-0000000000BB")!
        let messageID = UUID(uuidString: "00000000-0000-0000-0000-0000000000CC")!
        let responseID = UUID(uuidString: "00000000-0000-0000-0000-0000000000DD")!
        let uuidSequence = LockedValue([conversationID, messageID, responseID])
        let idGenerator = IdGenerator {
            uuidSequence.withValue { storage in
                guard storage.isEmpty == false else {
                    XCTFail("UUID sequence exhausted")
                    return UUID()
                }

                return storage.removeFirst()
            }
        }

        let submittedEvents = LockedValue<[ProviderResponseCreateEvent]>([])
        let createdConversations = LockedValue<[(UUID, Date, ConversationState)]>([])
        let updatedStates = LockedValue<[(UUID, ConversationState)]>([])
        let importedMessages = LockedValue<[MessageDTO]>([])
        let markedActivity = LockedValue<[(UUID, Date)]>([])
        let recordedTerminalEvents = LockedValue<[LlmSessionEvent]>([])
        let recordedActiveAssignments = LockedValue<[UUID?]>([])
        let latestStates = LockedValue<[UUID: ConversationState]>([:])

        let registry = SessionRegistry()
        let policy = SessionPolicy(eventBufferLimit: 8)
        let capability = TestLlmCapability()

        let descriptor = ProviderDescriptor(
            id: providerID,
            kind: .ollama,
            baseURL: "http://localhost:11434",
            connectionType: .http
        )

        let liveFactory = LlmCapabilityFactory { _ in capability }
        let liveWorkflow = ChatWorkflowClient.live(
            registry: registry,
            capabilityFactory: liveFactory,
            policy: policy,
            uuid: idGenerator
        )

        let submit = liveWorkflow.submit
        let cancel = liveWorkflow.cancelActive
        let register = liveWorkflow.registerTerminalEvent
        let requiresConnection = liveWorkflow.requiresConnection
        let reset = liveWorkflow.reset

        let selectionSnapshot = RoleSelectionSnapshot(
            instanceId: providerID,
            resourceID: "gemma3",
            params: LLMParams(),
            updatedAt: Date(timeIntervalSince1970: 1_700_000_000)
        )

        let fixedDate = Date(timeIntervalSince1970: 1_700_000_000)

        let store = TestStore(initialState: ChatConversationFeature.State()) {
            ChatConversationFeature()
        }

        store.dependencies.uuid = idGenerator
        store.dependencies.date = DateGenerator { fixedDate }
        store.dependencies.chatWorkflow = ChatWorkflowClient(
            submit: { event, descriptor in
                submittedEvents.withValue { $0.append(event) }
                try await submit(event, descriptor)
            },
            cancelActive: { conversationID, descriptor in
                await cancel(conversationID, descriptor)
            },
            registerTerminalEvent: { event in
                recordedTerminalEvents.withValue { $0.append(event) }
                await register(event)
            },
            requiresConnection: { descriptor in
                requiresConnection(descriptor)
            },
            reset: {
                await reset()
            }
        )
        store.dependencies.sessionRegistry = registry
        store.dependencies.llmCapabilityFactory = liveFactory
        store.dependencies.sessionPolicy = policy
        store.dependencies.chatSelection.llmProviderDescriptor = { descriptor }
        store.dependencies.chatSelection.llmSelection = { selectionSnapshot }
        store.dependencies.chatSettings.activeConversationId = { nil }
        store.dependencies.chatSettings.setActiveConversationId = { id in
            recordedActiveAssignments.withValue { $0.append(id) }
        }
        store.dependencies.conversations.createWithId = { id, _, createdAt, state in
            createdConversations.withValue { storage in
                storage.append((id, createdAt, state))
            }
            latestStates.withValue { storage in
                storage[id] = state
            }
        }
        store.dependencies.conversations.updateState = { id, state in
            updatedStates.withValue { storage in
                storage.append((id, state))
            }
            latestStates.withValue { storage in
                storage[id] = state
            }
        }
        store.dependencies.conversations.markActivity = { id, date in
            markedActivity.withValue { storage in
                storage.append((id, date))
            }
        }
        store.dependencies.conversations.snapshot = { id in
            let state = latestStates.withValue { storage in
                storage[id]
            } ?? .idle
            return ConversationSnapshot(
                id: id,
                title: nil,
                createdAt: fixedDate,
                lastActivityAt: fixedDate,
                state: state
            )
        }
        store.dependencies.messages.upsert = { _ in }
        store.dependencies.messages.importMessages = { dtos in
            importedMessages.withValue { storage in
                storage.append(contentsOf: dtos)
            }
        }

        await store.send(.sendText("Hello")) { state in
            state.activeConversationId = conversationID
            state.mode = .loading
            state.isSessionConnected = false
            state.hasRequestedPrimarySync = false
            state.activeDescriptor = nil
            state.nextBufferedOrder = 1
            state.bufferedMessages = [
                messageID: .init(
                    id: messageID,
                    conversationId: conversationID,
                    payload: .init(text: "Hello", id: messageID),
                    order: 1,
                    createdAt: fixedDate
                )
            ]
        }

        await store.receive(
            ._startSession(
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

        await store.receive(.flushBufferedMessages) { state in
            state.isFlushInFlight = true
        }

        try await Task.sleep(nanoseconds: 10_000_000)

        let messageEvent = ServerBackedLLMMessageCreatedEvent(
            conversationID: conversationID,
            messageID: UUID(uuidString: "00000000-0000-0000-0000-0000000000EE")!,
            seq: 1,
            role: .assistant,
            text: "Hi there",
            createdAt: Date(timeIntervalSince1970: 1_700_000_001),
            updatedAt: Date(timeIntervalSince1970: 1_700_000_001),
            isDeleted: false
        )
        await capability.send(.messageCreated(messageEvent))

        await store.receive(.sessionEvent(.messageCreated(messageEvent))) { state in
            state.bufferedMessages.removeAll()
            if state.mode == .loading {
                state.mode = .idle
            }
        }

        let completedEvent = ServerBackedLLMResponseCompletedEvent(
            conversationID: conversationID,
            responseID: responseID,
            updatedAt: Date(timeIntervalSince1970: 1_700_000_002)
        )
        await capability.send(.responseCompleted(completedEvent))

        await store.receive(.sessionEvent(.responseCompleted(completedEvent))) { state in
            state.isFlushInFlight = false
        }

        await store.finish()

        XCTAssertEqual(submittedEvents.get().count, 1)
        XCTAssertEqual(submittedEvents.get().first?.conversation_id, conversationID)

        XCTAssertEqual(recordedActiveAssignments.get(), [conversationID])

        XCTAssertEqual(createdConversations.get().count, 1)
        XCTAssertEqual(createdConversations.get().first?.0, conversationID)
        XCTAssertEqual(createdConversations.get().first?.1, fixedDate)
        XCTAssertEqual(createdConversations.get().first?.2, .sending)

        let states = updatedStates.get()
        XCTAssertEqual(states.map(\.0), Array(repeating: conversationID, count: states.count))
        XCTAssertEqual(
            states.map(\.1),
            [.sending, .sending, .streaming, .idle]
        )

        XCTAssertEqual(markedActivity.get().count, 1)
        XCTAssertEqual(markedActivity.get().first?.0, conversationID)
        XCTAssertEqual(markedActivity.get().first?.1, fixedDate)

        XCTAssertEqual(importedMessages.get().count, 1)
        XCTAssertEqual(importedMessages.get().first?.conversation_id, conversationID)
        XCTAssertEqual(importedMessages.get().first?.text, "Hi there")

        let terminalEvents = recordedTerminalEvents.get()
        XCTAssertEqual(terminalEvents, [.responseCompleted(completedEvent)])

        XCTAssertEqual(store.state.activeConversationId, conversationID)
        XCTAssertEqual(store.state.mode, .idle)
        XCTAssertTrue(store.state.bufferedMessages.isEmpty)
    }

    func testLocalHttpProviderImmediateCompletionDeliversResponse() async throws {
        let providerID = UUID(uuidString: "00000000-0000-0000-0000-0000000000A1")!
        let conversationID = UUID(uuidString: "00000000-0000-0000-0000-0000000000B1")!
        let userMessageID = UUID(uuidString: "00000000-0000-0000-0000-0000000000C1")!
        let responseID = UUID(uuidString: "00000000-0000-0000-0000-0000000000D1")!
        let providerMessageID = UUID(uuidString: "00000000-0000-0000-0000-0000000000E1")!

        let uuidSequence = LockedValue([conversationID, userMessageID, responseID])
        let idGenerator = IdGenerator {
            uuidSequence.withValue { storage in
                guard storage.isEmpty == false else {
                    XCTFail("UUID sequence exhausted")
                    return UUID()
                }

                return storage.removeFirst()
            }
        }

        let providerUUIDs = LockedValue([providerMessageID])
        let provider = ImmediateLLMProvider(responseText: "Hi from provider") {
            providerUUIDs.withValue { storage in
                guard storage.isEmpty == false else {
                    XCTFail("Provider UUID sequence exhausted")
                    return UUID()
                }

                return storage.removeFirst()
            }
        }

        let submittedEvents = LockedValue<[ProviderResponseCreateEvent]>([])
        let updatedStates = LockedValue<[(UUID, ConversationState)]>([])
        let importedMessages = LockedValue<[MessageDTO]>([])
        let createdConversations = LockedValue<[(UUID, Date, ConversationState)]>([])
        let recordedTerminalEvents = LockedValue<[LlmSessionEvent]>([])
        let recordedActiveAssignments = LockedValue<[UUID?]>([])
        let markedActivity = LockedValue<[(UUID, Date)]>([])
        let latestStates = LockedValue<[UUID: ConversationState]>([:])

        let registry = SessionRegistry()
        let policy = SessionPolicy(eventBufferLimit: 8)
        let descriptor = ProviderDescriptor(
            id: providerID,
            kind: .ollama,
            baseURL: "http://localhost:11434",
            connectionType: .http
        )

        let capabilityFactory = LlmCapabilityFactory { descriptor in
            LegacyLlmCapabilityAdapter(
                descriptor: descriptor,
                provider: provider,
                eventBufferLimit: policy.eventBufferLimit,
                dateProvider: { Date(timeIntervalSince1970: 1_700_000_000) },
                uuidProvider: provider.uuidProvider
            )
        }

        let liveWorkflow = ChatWorkflowClient.live(
            registry: registry,
            capabilityFactory: capabilityFactory,
            policy: policy,
            uuid: idGenerator
        )

        let submit = liveWorkflow.submit
        let cancel = liveWorkflow.cancelActive
        let register = liveWorkflow.registerTerminalEvent
        let requiresConnection = liveWorkflow.requiresConnection
        let reset = liveWorkflow.reset

        let selectionSnapshot = RoleSelectionSnapshot(
            instanceId: providerID,
            resourceID: "gemma3",
            params: LLMParams(),
            updatedAt: Date(timeIntervalSince1970: 1_700_000_000)
        )

        let fixedDate = Date(timeIntervalSince1970: 1_700_000_000)

        let store = TestStore(initialState: ChatConversationFeature.State()) {
            ChatConversationFeature()
        }

        store.dependencies.uuid = idGenerator
        store.dependencies.date = DateGenerator { fixedDate }
        store.dependencies.chatWorkflow = ChatWorkflowClient(
            submit: { event, descriptor in
                submittedEvents.withValue { $0.append(event) }
                try await submit(event, descriptor)
            },
            cancelActive: { conversationID, descriptor in
                await cancel(conversationID, descriptor)
            },
            registerTerminalEvent: { event in
                recordedTerminalEvents.withValue { $0.append(event) }
                await register(event)
            },
            requiresConnection: { descriptor in
                requiresConnection(descriptor)
            },
            reset: {
                await reset()
            }
        )
        store.dependencies.sessionRegistry = registry
        store.dependencies.llmCapabilityFactory = capabilityFactory
        store.dependencies.sessionPolicy = policy
        store.dependencies.chatSelection.llmProviderDescriptor = { descriptor }
        store.dependencies.chatSelection.llmSelection = { selectionSnapshot }
        store.dependencies.chatSettings.activeConversationId = { nil }
        store.dependencies.chatSettings.setActiveConversationId = { id in
            recordedActiveAssignments.withValue { $0.append(id) }
        }
        store.dependencies.conversations.createWithId = { id, _, createdAt, state in
            createdConversations.withValue { storage in
                storage.append((id, createdAt, state))
            }
            latestStates.withValue { storage in
                storage[id] = state
            }
        }
        store.dependencies.conversations.updateState = { id, state in
            updatedStates.withValue { storage in
                storage.append((id, state))
            }
            latestStates.withValue { storage in
                storage[id] = state
            }
        }
        store.dependencies.conversations.markActivity = { id, date in
            markedActivity.withValue { storage in
                storage.append((id, date))
            }
        }
        store.dependencies.conversations.snapshot = { id in
            let state = latestStates.withValue { storage in
                storage[id]
            } ?? .idle
            return ConversationSnapshot(
                id: id,
                title: nil,
                createdAt: fixedDate,
                lastActivityAt: fixedDate,
                state: state
            )
        }
        store.dependencies.messages.upsert = { _ in }
        store.dependencies.messages.importMessages = { dtos in
            importedMessages.withValue { storage in
                storage.append(contentsOf: dtos)
            }
        }

        await store.send(.sendText("Hello")) { state in
            state.activeConversationId = conversationID
            state.mode = .loading
            state.isSessionConnected = false
            state.hasRequestedPrimarySync = false
            state.activeDescriptor = nil
            state.nextBufferedOrder = 1
            state.bufferedMessages = [
                userMessageID: .init(
                    id: userMessageID,
                    conversationId: conversationID,
                    payload: .init(text: "Hello", id: userMessageID),
                    order: 1,
                    createdAt: fixedDate
                )
            ]
        }

        await store.receive(
            ._startSession(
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

        await store.receive(.flushBufferedMessages) { state in
            state.isFlushInFlight = true
        }

        await store.receive(.sessionEvent(.connected)) { state in
            state.isSessionConnected = true
            if state.mode == .loading {
                state.mode = .idle
            }
            state.hasRequestedPrimarySync = true
        }

        await store.receive(.delegate(.requestPrimarySync))

        await store.receive(.sessionEvent(.responseCreated(.init(
            conversationID: conversationID,
            responseID: responseID,
            createdAt: fixedDate,
            model: selectionSnapshot.resourceID
        )))) { state in
            state.mode = .idle
        }

        await store.receive(.sessionEvent(.messageCreated(.init(
            conversationID: conversationID,
            messageID: providerMessageID,
            seq: 0,
            role: .assistant,
            text: "Hi from provider",
            createdAt: fixedDate,
            updatedAt: fixedDate,
            isDeleted: false
        )))) { state in
            state.bufferedMessages.removeAll()
            if state.mode == .loading {
                state.mode = .idle
            }
        }

        await store.receive(.sessionEvent(.responseCompleted(.init(
            conversationID: conversationID,
            responseID: responseID,
            updatedAt: fixedDate
        )))) { state in
            state.isFlushInFlight = false
        }

        await store.finish()

        XCTAssertEqual(submittedEvents.get().count, 1)
        XCTAssertEqual(submittedEvents.get().first?.conversation_id, conversationID)

        XCTAssertEqual(recordedActiveAssignments.get(), [conversationID])

        XCTAssertEqual(createdConversations.get().count, 1)
        XCTAssertEqual(createdConversations.get().first?.0, conversationID)
        XCTAssertEqual(createdConversations.get().first?.1, fixedDate)
        XCTAssertEqual(createdConversations.get().first?.2, .sending)

        let states = updatedStates.get()
        XCTAssertEqual(states.map(\.0), Array(repeating: conversationID, count: states.count))
        XCTAssertEqual(states.map(\.1), [.sending, .sending, .streaming, .streaming, .idle])

        XCTAssertEqual(markedActivity.get().count, 1)
        XCTAssertEqual(markedActivity.get().first?.0, conversationID)
        XCTAssertEqual(markedActivity.get().first?.1, fixedDate)

        XCTAssertEqual(importedMessages.get().count, 1)
        XCTAssertEqual(importedMessages.get().first?.conversation_id, conversationID)
        XCTAssertEqual(importedMessages.get().first?.text, "Hi from provider")

        XCTAssertEqual(recordedTerminalEvents.get(), [.responseCompleted(.init(
            conversationID: conversationID,
            responseID: responseID,
            updatedAt: fixedDate
        ))])

        XCTAssertEqual(store.state.activeConversationId, conversationID)
        XCTAssertEqual(store.state.mode, .idle)
        XCTAssertTrue(store.state.bufferedMessages.isEmpty)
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

private struct ImmediateLLMProvider: LLMProvider {
    let responseText: String
    let uuidProvider: @Sendable () -> UUID

    init(responseText: String, uuidProvider: @escaping @Sendable () -> UUID) {
        self.responseText = responseText
        self.uuidProvider = uuidProvider
    }

    nonisolated func probeConnection() async throws {}

    nonisolated func listModels() async throws -> [String] { ["gemma3"] }

    nonisolated func startStreamingCompletion(
        model _: String,
        promptParts _: [String]
    ) -> AsyncThrowingStream<LLMStreamEvent, Error> {
        AsyncThrowingStream { continuation in
            continuation.yield(.token(LLMStreamToken(textChunk: responseText)))
            continuation.yield(.done)
            continuation.finish()
        }
    }

    nonisolated func handleProviderResponseCreate(
        _ event: ProviderResponseCreateEvent,
        connectionId _: UUID,
        context _: LLMProviderRealtimeContext
    ) async {
        _ = event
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
