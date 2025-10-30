import ComposableArchitecture
import Foundation
import XCTest
@testable import Valdis

@MainActor
final class ChatConversationFeatureTests: XCTestCase {
    func testSetActiveConversationStartsSessionAndHandlesConnection() async throws {
        let conversationID = UUID()
        let provider = makeProviderSnapshot(kind: .serverBacked, baseURL: "https://example.com")
        let descriptor = ProviderDescriptor(snapshot: provider)
        let capability = TestLlmCapability()
        let registry = SessionRegistry()

        let store = TestStore(initialState: ChatConversationFeature.State()) {
            ChatConversationFeature()
        }

        store.dependencies.chatSelection.llmProvider = { provider }
        store.dependencies.chatSettings.setActiveConversationId = { _ in }
        store.dependencies.sessionRegistry = registry
        store.dependencies.llmCapabilityFactory = LlmCapabilityFactory { _ in capability }
        store.dependencies.sessionPolicy = SessionPolicy(eventBufferLimit: 8)
        store.dependencies.conversations.markActivity = { _, _ in }
        store.dependencies.conversations.updateState = { _, _ in }
        store.dependencies.chat.submit = { _, _ in }
        store.dependencies.chat.cancelActive = { _, _ in }
        store.dependencies.chat.registerTerminalEvent = { _ in }
        store.dependencies.chat.requiresConnection = { _ in false }
        store.dependencies.chatSelection.llmSelection = { nil }
        store.dependencies.chatSelection.llmContext = constantLlmContext(
            selection: nil,
            provider: provider
        )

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
        await store.receive(.flushBufferedMessages)

        await capability.finish()
        await store.finish()
    }

    func testSwitchingConversationDoesNotTriggerPrimarySyncWhenDescriptorMatches() async throws {
        let initialConversationID = UUID()
        let nextConversationID = UUID()
        let provider = makeProviderSnapshot(kind: .serverBacked, baseURL: "https://example.com")
        let descriptor = ProviderDescriptor(snapshot: provider)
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

        store.dependencies.chatSelection.llmProvider = { provider }
        store.dependencies.chatSelection.llmSelection = { nil }
        store.dependencies.chatSelection.llmContext = constantLlmContext(
            selection: nil,
            provider: provider
        )
        store.dependencies.chatSettings.setActiveConversationId = { _ in }
        store.dependencies.sessionRegistry = registry
        store.dependencies.llmCapabilityFactory = LlmCapabilityFactory { _ in capability }
        store.dependencies.sessionPolicy = SessionPolicy(eventBufferLimit: 8)
        store.dependencies.conversations.updateState = { _, _ in }
        store.dependencies.conversations.markActivity = { _, _ in }
        store.dependencies.chat.submit = { _, _ in }
        store.dependencies.chat.cancelActive = { _, _ in }
        store.dependencies.chat.registerTerminalEvent = { _ in }
        store.dependencies.chat.requiresConnection = { _ in false }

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
        )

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

    func testReselectErroredConversationRetriesBootstrap() async throws {
        let conversationID = UUID()
        let provider = makeProviderSnapshot(kind: .serverBacked, baseURL: "https://example.com")
        let descriptor = ProviderDescriptor(snapshot: provider)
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

        store.dependencies.chatSelection.llmProvider = { provider }
        store.dependencies.chatSettings.setActiveConversationId = { _ in }
        store.dependencies.sessionRegistry = registry
        store.dependencies.llmCapabilityFactory = LlmCapabilityFactory { _ in capability }
        store.dependencies.sessionPolicy = SessionPolicy(eventBufferLimit: 8)
        store.dependencies.chatSelection.llmSelection = { nil }
        store.dependencies.chatSelection.llmContext = constantLlmContext(
            selection: nil,
            provider: provider
        )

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
        let provider = makeProviderSnapshot(kind: .serverBacked, baseURL: "https://example.com")
        let descriptor = ProviderDescriptor(snapshot: provider)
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
        let provider = makeProviderSnapshot(
            kind: .serverBacked,
            baseURL: "https://example.com"
        )
        let descriptor = ProviderDescriptor(snapshot: provider)
        let capability = TestLlmCapability()
        let registry = SessionRegistry()
        let conversationID = UUID()
        let messageID = UUID()
        let generatedUUIDs = LockedValue<[UUID]>([conversationID, messageID])
        let fixedDate = Date(timeIntervalSince1970: 1_700_000_000)
        let savedSnapshots = LockedValue<[TempMessageSnapshot]>([])
        let createdTempConversations = LockedValue<[TempConversationSnapshot]>([])
        let createdConversations = LockedValue<[(UUID, Date, ConversationState)]>([])
        let submittedEvents = LockedValue<[ProviderResponseCreateEvent]>([])
        let storedConversationStates = LockedValue<[(UUID, ConversationState)]>([])
        let activeConversationAssignments = LockedValue<[UUID?]>([])

        let store = TestStore(initialState: ChatConversationFeature.State()) {
            ChatConversationFeature()
        }

        let selectionSnapshot = RoleSelectionSnapshot<LLMParams>(
            instanceId: UUID(),
            resourceID: "test-model",
            params: nil,
            updatedAt: fixedDate
        )
        store.dependencies.chatSelection.llmProvider = { provider }
        store.dependencies.chatSelection.llmSelection = { selectionSnapshot }
        store.dependencies.chatSelection.llmContext = constantLlmContext(
            selection: selectionSnapshot,
            provider: provider
        )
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
        var storageClient = StorageClient.unimplemented
        storageClient.tempHistory = StorageTempHistoryClient(
            createConversation: { snapshot in
                createdTempConversations.withValue { storage in
                    storage.append(snapshot)
                }
            },
            createMessage: { snapshot in
                savedSnapshots.withValue { storage in
                    storage.append(snapshot)
                }
            },
            promoteConversation: { _, _ in },
            promoteMessage: { _, _ in
                MessagePromotionResult(
                    promotedMessageIDs: [],
                    cursor: MessagePromotionCursor(),
                    didAdvanceCursor: false
                )
            },
            deleteConversation: { _ in },
            deleteMessage: { _ in }
        )
        store.dependencies.storageClient = storageClient
        store.dependencies.chat.submit = { event, _ in
            submittedEvents.withValue { storage in
                storage.append(event)
            }
        }
        store.dependencies.chat.cancelActive = { _, _ in }
        store.dependencies.chat.registerTerminalEvent = { _ in }
        store.dependencies.chat.requiresConnection = { _ in false }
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
        XCTAssertEqual(createdTempConversations.get().map(\.id), [conversationID])
        XCTAssertEqual(savedSnapshots.get().map(\.id), [messageID])
        XCTAssertTrue(savedSnapshots.get().allSatisfy { $0.isAcknowledged == false })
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
        let provider = makeProviderSnapshot(
            kind: .serverBacked,
            baseURL: "https://example.com"
        )
        let descriptor = ProviderDescriptor(snapshot: provider)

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

        store.dependencies.chat.requiresConnection = { _ in false }
        store.dependencies.chat.cancelActive = { _, _ in }
        store.dependencies.chat.registerTerminalEvent = { _ in }
        store.dependencies.chat.submit = { event, _ in
            submittedConversationIDs.withValue { storage in
                storage.append(event.conversation_id)
            }
        }
        store.dependencies.chatSelection.llmSelection = { nil }
        store.dependencies.chatSelection.llmProvider = { provider }
        store.dependencies.chatSelection.llmContext = constantLlmContext(
            selection: nil,
            provider: provider
        )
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

        let createdTemps = LockedValue<[TempMessageSnapshot]>([])
        let promotions = LockedValue<[(TempMessageSnapshot, MessageSnapshot)]>([])

        var storageClient = StorageClient.unimplemented
        storageClient.tempHistory = StorageTempHistoryClient(
            createConversation: { _ in },
            createMessage: { snapshot in
                createdTemps.withValue { storage in
                    storage.append(snapshot)
                }
            },
            promoteConversation: { _, _ in },
            promoteMessage: { temp, durable in
                promotions.withValue { storage in
                    storage.append((temp, durable))
                }
                return MessagePromotionResult(
                    promotedMessageIDs: [durable.id],
                    cursor: MessagePromotionCursor(
                        lastSyncTimestamp: durable.updatedAt,
                        lastMessageID: durable.id
                    ),
                    didAdvanceCursor: true
                )
            },
            deleteConversation: { _ in },
            deleteMessage: { _ in }
        )
        store.dependencies.storageClient = storageClient
        store.dependencies.conversations.markActivity = { id, date in
            markedActivity.withValue { storage in
                storage.append((id, date))
            }
        }
        store.dependencies.conversations.updateState = { _, _ in }
        store.dependencies.chat.submit = { _, _ in }
        store.dependencies.chat.cancelActive = { _, _ in }
        store.dependencies.chat.registerTerminalEvent = { _ in }
        store.dependencies.chat.requiresConnection = { _ in false }
        store.dependencies.chatSelection.llmProvider = { nil }
        store.dependencies.chatSelection.llmSelection = { nil }
        store.dependencies.chatSelection.llmContext = constantLlmContext(
            selection: nil,
            provider: nil
        )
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

        XCTAssertEqual(createdTemps.get().count, 1)
        XCTAssertEqual(createdTemps.get().first?.id, messageID)
        XCTAssertEqual(promotions.get().count, 1)
        XCTAssertEqual(promotions.get().first?.1.id, messageID)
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

        store.dependencies.chat.registerTerminalEvent = { event in
            recordedEvents.withValue { storage in
                storage.append(event)
            }
        }
        store.dependencies.chat.requiresConnection = { _ in false }
        store.dependencies.chat.cancelActive = { _, _ in }
        store.dependencies.chat.submit = { _, _ in }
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
        let markedActivity = LockedValue<[(UUID, Date)]>([])
        let createdTemps = LockedValue<[TempMessageSnapshot]>([])
        let promotedMessages = LockedValue<[(TempMessageSnapshot, MessageSnapshot)]>([])
        let recordedTerminalEvents = LockedValue<[LlmSessionEvent]>([])
        let recordedActiveAssignments = LockedValue<[UUID?]>([])
        let latestStates = LockedValue<[UUID: ConversationState]>([:])

        let registry = SessionRegistry()
        let policy = SessionPolicy(eventBufferLimit: 8)
        let capability = TestLlmCapability()

        let provider = makeProviderSnapshot(
            id: providerID,
            kind: .ollama,
            baseURL: "http://localhost:11434"
        )
        let descriptor = ProviderDescriptor(snapshot: provider)

        let liveFactory = LlmCapabilityFactory { _ in capability }
        let liveClient = ChatClient.live(
            registry: registry,
            capabilityFactory: liveFactory,
            policy: policy,
            uuid: idGenerator
        )

        let submit = liveClient.submit
        let cancel = liveClient.cancelActive
        let register = liveClient.registerTerminalEvent
        let reset = liveClient.reset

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
        store.dependencies.chat = ChatClient(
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
            requiresConnection: { _ in
                false
            },
            reset: {
                await reset()
            }
        )
        store.dependencies.sessionRegistry = registry
        store.dependencies.llmCapabilityFactory = liveFactory
        store.dependencies.sessionPolicy = policy
        store.dependencies.chatSelection.llmProvider = { provider }
        store.dependencies.chatSelection.llmSelection = { selectionSnapshot }
        store.dependencies.chatSelection.llmContext = constantLlmContext(
            selection: selectionSnapshot,
            provider: provider
        )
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
        var storageClient = StorageClient.unimplemented
        storageClient.tempHistory = StorageTempHistoryClient(
            createConversation: { _ in },
            createMessage: { snapshot in
                createdTemps.withValue { storage in
                    storage.append(snapshot)
                }
            },
            promoteConversation: { _, _ in },
            promoteMessage: { temp, durable in
                promotedMessages.withValue { storage in
                    storage.append((temp, durable))
                }
                return MessagePromotionResult(
                    promotedMessageIDs: [durable.id],
                    cursor: MessagePromotionCursor(
                        lastSyncTimestamp: durable.updatedAt,
                        lastMessageID: durable.id
                    ),
                    didAdvanceCursor: true
                )
            },
            deleteConversation: { _ in },
            deleteMessage: { _ in }
        )
        store.dependencies.storageClient = storageClient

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
                    queueOperations: [],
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

        await capability.finish()
        await store.finish()

        let events = submittedEvents.get()
        XCTAssertFalse(events.isEmpty)
        XCTAssertTrue(events.allSatisfy { $0.conversation_id == conversationID })

        XCTAssertEqual(recordedActiveAssignments.get(), [conversationID])

        let creations = createdConversations.get()
        XCTAssertFalse(creations.isEmpty)
        XCTAssertTrue(creations.allSatisfy { $0.0 == conversationID })
        XCTAssertTrue(creations.contains { $0.1 == fixedDate && $0.2 == .sending })

        let states = updatedStates.get()
        XCTAssertEqual(states.map(\.0), Array(repeating: conversationID, count: states.count))
        XCTAssertEqual(
            states.map(\.1),
            [.sending, .sending, .streaming, .idle]
        )

        let activity = markedActivity.get()
        XCTAssertFalse(activity.isEmpty)
        XCTAssertTrue(activity.allSatisfy { $0.0 == conversationID })
        XCTAssertTrue(activity.contains { $0.0 == conversationID && $0.1 == fixedDate })

        XCTAssertEqual(createdTemps.get().first?.conversationId, conversationID)
        XCTAssertEqual(promotedMessages.get().count, 1)
        XCTAssertEqual(promotedMessages.get().first?.1.conversationId, conversationID)
        XCTAssertEqual(promotedMessages.get().first?.1.text, "Hi there")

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

        let submittedEvents = LockedValue<[ProviderResponseCreateEvent]>([])
        let updatedStates = LockedValue<[(UUID, ConversationState)]>([])
        let createdConversations = LockedValue<[(UUID, Date, ConversationState)]>([])
        let recordedTerminalEvents = LockedValue<[LlmSessionEvent]>([])
        let recordedActiveAssignments = LockedValue<[UUID?]>([])
        let markedActivity = LockedValue<[(UUID, Date)]>([])
        let latestStates = LockedValue<[UUID: ConversationState]>([:])
        let createdTemps = LockedValue<[TempMessageSnapshot]>([])
        let promotedMessages = LockedValue<[(TempMessageSnapshot, MessageSnapshot)]>([])

        let registry = SessionRegistry()
        let policy = SessionPolicy(eventBufferLimit: 8)
        let provider = makeProviderSnapshot(
            id: providerID,
            kind: .ollama,
            baseURL: "http://localhost:11434"
        )
        let descriptor = ProviderDescriptor(snapshot: provider)

        let capability = TestLlmCapability()
        let capabilityFactory = LlmCapabilityFactory { _ in
            capability
        }

        let liveClient = ChatClient.live(
            registry: registry,
            capabilityFactory: capabilityFactory,
            policy: policy,
            uuid: idGenerator
        )

        let submit = liveClient.submit
        let cancel = liveClient.cancelActive
        let register = liveClient.registerTerminalEvent
        let requiresConnection = liveClient.requiresConnection
        let reset = liveClient.reset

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
        store.dependencies.chat = ChatClient(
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
        store.dependencies.chatSelection.llmProvider = { provider }
        store.dependencies.chatSelection.llmSelection = { selectionSnapshot }
        store.dependencies.chatSelection.llmContext = constantLlmContext(
            selection: selectionSnapshot,
            provider: provider
        )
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
        var storageClient = StorageClient.unimplemented
        storageClient.tempHistory = StorageTempHistoryClient(
            createConversation: { _ in },
            createMessage: { snapshot in
                createdTemps.withValue { storage in
                    storage.append(snapshot)
                }
            },
            promoteConversation: { _, _ in },
            promoteMessage: { temp, durable in
                promotedMessages.withValue { storage in
                    storage.append((temp, durable))
                }
                return MessagePromotionResult(
                    promotedMessageIDs: [durable.id],
                    cursor: MessagePromotionCursor(
                        lastSyncTimestamp: durable.updatedAt,
                        lastMessageID: durable.id
                    ),
                    didAdvanceCursor: true
                )
            },
            deleteConversation: { _ in },
            deleteMessage: { _ in }
        )
        store.dependencies.storageClient = storageClient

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
                    queueOperations: [],
                    recovery: .init(conversationId: conversationID)
                )
            )
        ) { state in
            state.activeDescriptor = descriptor
        }

        await store.receive(.flushBufferedMessages) { state in
            state.isFlushInFlight = true
        }

        await capability.send(.connected)
        await store.receive(.sessionEvent(.connected)) { state in
            state.isSessionConnected = true
            if state.mode == .loading {
                state.mode = .idle
            }
            state.hasRequestedPrimarySync = true
        }

        await store.receive(.delegate(.requestPrimarySync))

        let createdEvent = ServerBackedLLMResponseCreatedEvent(
            conversationID: conversationID,
            responseID: responseID,
            createdAt: fixedDate,
            model: selectionSnapshot.resourceID
        )
        await capability.send(.responseCreated(createdEvent))
        await store.receive(.sessionEvent(.responseCreated(createdEvent)))

        let messageEvent = ServerBackedLLMMessageCreatedEvent(
            conversationID: conversationID,
            messageID: providerMessageID,
            seq: 0,
            role: .assistant,
            text: "Hi from provider",
            createdAt: fixedDate,
            updatedAt: fixedDate,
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
            updatedAt: fixedDate
        )
        await capability.send(.responseCompleted(completedEvent))
        await store.receive(.sessionEvent(.responseCompleted(completedEvent))) { state in
            state.isFlushInFlight = false
        }

        await capability.finish()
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

        let activity = markedActivity.get()
        XCTAssertFalse(activity.isEmpty)
        XCTAssertTrue(activity.allSatisfy { $0.0 == conversationID })
        XCTAssertTrue(activity.contains { $0.0 == conversationID && $0.1 == fixedDate })

        XCTAssertEqual(createdTemps.get().first?.conversationId, conversationID)
        XCTAssertEqual(promotedMessages.get().count, 1)
        XCTAssertEqual(promotedMessages.get().first?.1.conversationId, conversationID)
        XCTAssertEqual(promotedMessages.get().first?.1.text, "Hi from provider")

        XCTAssertEqual(recordedTerminalEvents.get(), [.responseCompleted(completedEvent)])

        XCTAssertEqual(store.state.activeConversationId, conversationID)
        XCTAssertEqual(store.state.mode, .idle)
        XCTAssertTrue(store.state.bufferedMessages.isEmpty)
    }
}

private func constantLlmContext(
    selection: RoleSelectionSnapshot<LLMParams>? = nil,
    provider: ProviderSnapshot? = nil
) -> @Sendable () async -> LlmSelectionContext {
    {
        LlmSelectionContext(
            selection: selection,
            provider: provider
        )
    }
}

private func makeProviderSnapshot(
    id: UUID = UUID(),
    kind: ProviderKind = .serverBacked,
    baseURL: String = "https://example.com"
) -> ProviderSnapshot {
    ProviderSnapshot(
        id: id,
        capability: .llm,
        kind: kind,
        label: "Test Provider",
        baseURL: baseURL,
        authKind: .none,
        keychainRef: "kc.test.\(UUID().uuidString)",
        updatedAt: .now
    )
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

