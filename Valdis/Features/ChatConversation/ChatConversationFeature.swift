import ComposableArchitecture
import Foundation

@Reducer
struct ChatConversationFeature {
    @ObservableState
    struct State: Equatable {
        enum Mode: Equatable {
            case idle
            case loading
            case error(String)
        }

        struct BufferedMessage: Equatable {
            var id: UUID
            var conversationId: UUID
            var payload: ProviderResponseCreateEvent.Message
            var order: Int
            var createdAt: Date
        }

        var mode: Mode
        var activeConversationId: UUID?
        var activeDescriptor: ProviderDescriptor?
        var bufferedMessages: [UUID: BufferedMessage]
        var nextBufferedOrder: Int
        var isSessionConnected: Bool
        var hasRequestedPrimarySync: Bool
        var isFlushInFlight: Bool

        init(
            mode: Mode = .idle,
            activeConversationId: UUID? = nil,
            activeDescriptor: ProviderDescriptor? = nil,
            bufferedMessages: [UUID: BufferedMessage] = [:],
            nextBufferedOrder: Int = 0,
            isSessionConnected: Bool = false,
            hasRequestedPrimarySync: Bool = false,
            isFlushInFlight: Bool = false
        ) {
            self.mode = mode
            self.activeConversationId = activeConversationId
            self.activeDescriptor = activeDescriptor
            self.bufferedMessages = bufferedMessages
            self.nextBufferedOrder = nextBufferedOrder
            self.isSessionConnected = isSessionConnected
            self.hasRequestedPrimarySync = hasRequestedPrimarySync
            self.isFlushInFlight = isFlushInFlight
        }
    }

    enum DelegateAction: Equatable {
        case requestPrimarySync
        case conversationEvent(ChatListFeature.ConversationEvent)
        case listResponse(ChatListFeature.ConversationListResponse)
        case listError(ChatListFeature.ConversationListError)
    }

    @CasePathable
    enum Action: Equatable {
        case setActiveConversation(UUID?)
        case sendText(String)
        case retryActiveInference
        case requestHistory(shouldFlush: Bool)
        case flushBufferedMessages
        case delegate(DelegateAction)
        case sessionEvent(LlmSessionEvent)
        case _startSession(
            conversationId: UUID,
            descriptor: ProviderDescriptor,
            startup: SessionStartup?
        )
        case _localSubmissionFinished(UUID, [UUID])
        case _localSubmissionFailed(UUID)
        case _conversationCreationFailed(UUID, String)
    }

    struct SessionStartup: Equatable, Sendable {
        struct Recovery: Equatable, Sendable {
            var conversationId: UUID
        }

        var queueOperations: [ConversationOp]
        var recovery: Recovery?
    }

    @Dependency(\.conversations) var conversations
    @Dependency(\.chatSettings) var chatSettings
    @Dependency(\.chatSelection) var chatSelection
    @Dependency(\.chat) var chatClient
    @Dependency(\.date) var date
    @Dependency(\.uuid) var uuid
    @Dependency(\.sessionRegistry) var sessionRegistry
    @Dependency(\.llmCapabilityFactory) var llmCapabilityFactory
    @Dependency(\.sessionPolicy) var sessionPolicy
    @Dependency(\.storageClient) var storageClient
    @Dependency(\.localMessageFacet) var localMessageFacet

    private enum CancelID: Hashable {
        case sessionStream
        case flush(UUID)
    }


    var body: some ReducerOf<Self> {
        Reduce { state, action in
            switch action {
            case let .setActiveConversation(id):
                let previousConversationId = state.activeConversationId
                let isSameConversation = previousConversationId == id
                let descriptorWasNil = state.activeDescriptor == nil
                let wasConnected = state.isSessionConnected
                let shouldBootstrap = id != nil && (
                    isSameConversation == false ||
                        descriptorWasNil ||
                        wasConnected == false
                )

                if isSameConversation, shouldBootstrap == false {
                    return .none
                }

                state.activeConversationId = id
                if id == nil {
                    state.activeDescriptor = nil
                }
                if id == nil || (shouldBootstrap && descriptorWasNil) {
                    state.hasRequestedPrimarySync = false
                }
                state.isSessionConnected = false
                state.mode = id == nil ? .idle : .loading
                state.isFlushInFlight = false

                var effects: [Effect<Action>] = [
                    .run { [chatSettings] _ in
                        await chatSettings.setActiveConversationId(id)
                    }
                ]

                if let previousConversationId {
                    effects.append(.cancel(id: CancelID.flush(previousConversationId)))
                }

                effects.append(.cancel(id: CancelID.sessionStream))

                if let id, shouldBootstrap {
                    effects.append(bootstrapSessionEffect(conversationId: id))
                }

                return .merge(effects)

            case let .sendText(text):
                let normalized = text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard normalized.isEmpty == false else { return .none }

                var conversationId = state.activeConversationId
                var createdConversationId: UUID?

                if conversationId == nil {
                    let newId = uuid.next()
                    conversationId = newId
                    createdConversationId = newId
                    state.activeConversationId = newId
                    state.mode = .loading
                    state.isSessionConnected = false
                    state.hasRequestedPrimarySync = false
                    state.activeDescriptor = nil
                    state.isFlushInFlight = false
                }

                guard let conversationId else { return .none }

                state.nextBufferedOrder += 1
                let messageId = uuid.next()
                let now = date()
                state.bufferedMessages[messageId] = .init(
                    id: messageId,
                    conversationId: conversationId,
                    payload: .init(text: normalized, id: messageId),
                    order: state.nextBufferedOrder,
                    createdAt: now
                )

                let tempSnapshot = TempMessageSnapshot(
                    id: messageId,
                    conversationId: conversationId,
                    role: .user,
                    text: normalized,
                    createdAt: now,
                    updatedAt: now,
                    isAcknowledged: false
                )

                let resolvedConversationID = conversationId
                let createdConversationID = createdConversationId
                let timestamp = now
                let tempHistory = storageClient.tempHistory

                var effects: [Effect<Action>] = []

                effects.append(
                    .run { [
                        chatSettings,
                        conversations,
                        chatSelection,
                        tempHistory,
                        tempSnapshot,
                        timestamp
                    ] send in
                        if let createdConversationID {
                            await chatSettings.setActiveConversationId(createdConversationID)
                            let tempConversation = TempConversationSnapshot(
                                id: createdConversationID,
                                title: nil,
                                createdAt: timestamp,
                                lastActivityAt: timestamp,
                                state: .sending
                            )
                            do {
                                try await tempHistory.createConversation(tempConversation)
                            } catch {}
                            do {
                                try await conversations.createWithId(
                                    createdConversationID,
                                    nil,
                                    timestamp,
                                    .sending
                                )
                            } catch {
                                try? await tempHistory.deleteConversation(createdConversationID)
                                await send(
                                    ._conversationCreationFailed(
                                        createdConversationID,
                                        String(describing: error)
                                    )
                                )
                                return
                            }

                            let selectionContext = await chatSelection.llmContext()
                            guard let provider = selectionContext.provider else {
                                let payload = ServerBackedErrorEvent(
                                    message: "Missing provider descriptor"
                                )
                                await send(.sessionEvent(.error(payload)))
                                return
                            }

                            // Prepare startup operations only if the provider requires queued conversation operations
                            let descriptor = ProviderDescriptor(snapshot: provider)
                            let authority = provider.conversationAuthority
                            let needsQueue = authority.requiresQueueing
                            let startup = SessionStartup(
                                queueOperations: needsQueue ? [.create(id: createdConversationID, title: nil)] : [],
                                recovery: .init(conversationId: createdConversationID)
                            )
                            await send(
                                ._startSession(
                                    conversationId: createdConversationID,
                                    descriptor: descriptor,
                                    startup: startup
                                )
                            )
                        }

                        do {
                            try await tempHistory.createMessage(tempSnapshot)
                        } catch {}

                        await markActivity(
                            conversations: conversations,
                            conversationId: resolvedConversationID,
                            at: timestamp
                        )
                        await updateConversationState(
                            conversations: conversations,
                            conversationId: resolvedConversationID,
                            state: .sending
                        )

                        await send(.flushBufferedMessages)
                    }
                )

                return .merge(effects)

            case .retryActiveInference:
                guard let conversationId = state.activeConversationId else { return .none }

                var effects: [Effect<Action>] = []

                if case .error = state.mode {
                    if state.isSessionConnected {
                        state.mode = .idle
                        effects.append(
                            .run { [conversations] _ in
                                await updateConversationState(
                                    conversations: conversations,
                                    conversationId: conversationId,
                                    state: .idle
                                )
                            }
                        )
                    } else {
                        state.mode = .loading
                    }
                }

                let buffered = state.bufferedMessages
                    .values
                    .filter { $0.conversationId == conversationId }
                    .sorted(by: { $0.order < $1.order })
                    .map(\.payload)

                guard buffered.isEmpty == false else {
                    return effects.isEmpty ? .none : .merge(effects)
                }

                effects.append(
                    flushEffect(
                        conversationId: conversationId,
                        messages: buffered,
                        isConnected: state.isSessionConnected
                    )
                )

                return .merge(effects)

            case .requestHistory(shouldFlush: _):
                return .none

            case .flushBufferedMessages:
                guard let activeConversationId = state.activeConversationId else { return .none }
                let messages = state.bufferedMessages
                    .values
                    .filter { $0.conversationId == activeConversationId }
                    .sorted(by: { $0.order < $1.order })
                guard messages.isEmpty == false else { return .none }
                guard state.isFlushInFlight == false else { return .none }
                state.isFlushInFlight = true
                return flushEffect(
                    conversationId: activeConversationId,
                    messages: messages.map(\.payload),
                    isConnected: state.isSessionConnected
                )

            case .delegate:
                return .none

            case let .sessionEvent(event):
                return handleSessionEvent(event, state: &state)

            case let ._startSession(conversationId, descriptor, startup):
                guard state.activeConversationId == conversationId else { return .none }
                if state.activeDescriptor != descriptor {
                    state.hasRequestedPrimarySync = false
                }
                state.activeDescriptor = descriptor
                return sessionSubscriptionEffect(
                    conversationId: conversationId,
                    descriptor: descriptor,
                    startup: startup
                )

            case let ._localSubmissionFinished(conversationId, messageIds):
                state.isFlushInFlight = false
                for messageId in messageIds {
                    state.bufferedMessages.removeValue(forKey: messageId)
                }
                guard state.activeConversationId == conversationId else { return .none }
                if state.bufferedMessages
                    .values
                    .contains(where: { $0.conversationId == conversationId }) {
                    return .send(.flushBufferedMessages)
                }
                return .none

            case let ._localSubmissionFailed(conversationId):
                state.isFlushInFlight = false
                return .none

            case let ._conversationCreationFailed(conversationId, message):
                state.bufferedMessages = state.bufferedMessages.filter {
                    $0.value.conversationId != conversationId
                }
                if state.activeConversationId == conversationId {
                    state.activeConversationId = nil
                    state.activeDescriptor = nil
                    state.mode = .error(message)
                    state.isSessionConnected = false
                    state.hasRequestedPrimarySync = false
                    return .merge([
                        .cancel(id: CancelID.sessionStream),
                        .run { [chatSettings] _ in
                            await chatSettings.setActiveConversationId(nil)
                        }
                    ])
                }
                return .none
            }
        }
    }

    private func bootstrapSessionEffect(conversationId: UUID) -> Effect<Action> {
        .run { [chatSelection] send in
            guard Task.isCancelled == false else { return }
            let selectionContext = await chatSelection.llmContext()
            if let provider = selectionContext.provider {
                guard Task.isCancelled == false else { return }
                await send(
                    ._startSession(
                        conversationId: conversationId,
                        descriptor: ProviderDescriptor(snapshot: provider),
                        startup: nil
                    )
                )
            } else {
                guard Task.isCancelled == false else { return }
                let payload = ServerBackedErrorEvent(message: "Missing provider descriptor")
                await send(.sessionEvent(.error(payload)))
            }
        }
    }

    private func sessionSubscriptionEffect(
        conversationId _: UUID,
        descriptor: ProviderDescriptor,
        startup: SessionStartup?
    ) -> Effect<Action> {
        let startupOperations = startup?.queueOperations ?? []
        let recovery = startup?.recovery
        return .run { [
            sessionRegistry,
            llmCapabilityFactory,
            sessionPolicy
        ] send in
            do {
                try await withSession(
                    registry: sessionRegistry,
                    factory: llmCapabilityFactory,
                    policy: sessionPolicy,
                    descriptor: descriptor
                ) { session in
                    if startupOperations.isEmpty == false {
                        for operation in startupOperations {
                            await session.enqueueConversationOperation(operation)
                        }
                    }
                    if descriptor.conversationAuthority.requiresQueueing {
                        let flushResult = try await session.performServerBackedLifecycle(
                            attach: {},
                            hydrate: {}
                        )

                        if let flushResult, flushResult == .stalled, let recovery {
                            await send(
                                ._conversationCreationFailed(
                                    recovery.conversationId,
                                    "Conversation queue flush stalled"
                                )
                            )
                            return
                        }
                    }
                    let events = await session.events()
                    for await event in events {
                        await send(.sessionEvent(event))
                    }
                }
            } catch is CancellationError {
            } catch {
                if let recovery {
                    await send(
                        ._conversationCreationFailed(
                            recovery.conversationId,
                            String(describing: error)
                        )
                    )
                } else {
                    let payload = ServerBackedErrorEvent(message: String(describing: error))
                    await send(.sessionEvent(.error(payload)))
                }
            }
        }
        .cancellable(id: CancelID.sessionStream, cancelInFlight: true)
    }

    private func handleSessionEvent(
        _ event: LlmSessionEvent,
        state: inout State
    ) -> Effect<Action> {
        switch event {
        case .connected:
            state.isSessionConnected = true
            if state.mode != .idle {
                state.mode = .idle
            }
            var effects: [Effect<Action>] = []
            if state.hasRequestedPrimarySync == false {
                state.hasRequestedPrimarySync = true
                effects.append(.send(.delegate(.requestPrimarySync)))
            }
            if state.isFlushInFlight == false {
                effects.append(.send(.flushBufferedMessages))
            }
            if let active = state.activeConversationId {
                effects.append(
                    .run { [conversations] _ in
                        await updateConversationState(
                            conversations: conversations,
                            conversationId: active,
                            state: .idle
                        )
                    }
                )
            }
            return .merge(effects)

        case .disconnected:
            state.isSessionConnected = false
            state.hasRequestedPrimarySync = false
            state.mode = .idle
            state.isFlushInFlight = false
            return .none

        case let .error(payload):
            guard let active = state.activeConversationId else { return .none }
            let normalizedErrorMessage = payload.message.trimmingCharacters(in: .whitespacesAndNewlines)
            if normalizedErrorMessage.caseInsensitiveCompare("Session cancelled") == .orderedSame {
                state.isSessionConnected = false
                state.hasRequestedPrimarySync = false
                state.mode = .idle
                state.isFlushInFlight = false
                return .run { [conversations] _ in
                    await updateConversationState(
                        conversations: conversations,
                        conversationId: active,
                        state: .idle
                    )
                }
            }
            state.isSessionConnected = false
            state.hasRequestedPrimarySync = false
            state.mode = .error(errorMessage(payload))
            state.isFlushInFlight = false
            return .run { [conversations] _ in
                await updateConversationState(
                    conversations: conversations,
                    conversationId: active,
                    state: .error(errorMessage(payload))
                )
            }

        case let .messageCreated(message):
            state.bufferedMessages = state.bufferedMessages.filter { _, buffered in
                buffered.conversationId != message.conversationID
            }
            if state.activeConversationId == message.conversationID,
               state.mode != .idle {
                state.mode = .idle
            }
            let tempHistory = storageClient.tempHistory
            let tempSnapshot = TempMessageSnapshot(
                id: message.messageID,
                conversationId: message.conversationID,
                role: message.role,
                text: message.text,
                createdAt: message.createdAt,
                updatedAt: message.updatedAt,
                isAcknowledged: true
            )
            let durableSnapshot = MessageSnapshot(
                id: message.messageID,
                conversationId: message.conversationID,
                seq: message.seq,
                isDeleted: message.isDeleted,
                role: message.role,
                text: message.text,
                createdAt: message.createdAt,
                updatedAt: message.updatedAt
            )
            return .merge([
                .run { [tempHistory, tempSnapshot, durableSnapshot] _ in
                    do {
                        try await tempHistory.createMessage(tempSnapshot)
                    } catch {}
                    do {
                        _ = try await tempHistory.promoteMessage(tempSnapshot, durableSnapshot)
                    } catch {}
                },
                .run { [conversations] _ in
                    await markActivity(
                        conversations: conversations,
                        conversationId: message.conversationID,
                        at: message.updatedAt
                    )
                }
            ])

        case let .responseCreated(response):
            if state.activeConversationId == response.conversationID {
                state.mode = .idle
            }
            return .run { [conversations] _ in
                await updateConversationState(
                    conversations: conversations,
                    conversationId: response.conversationID,
                    state: .streaming
                )
            }

        case let .responseCompleted(response):
            if state.activeConversationId == response.conversationID {
                state.mode = .idle
                state.isFlushInFlight = false
            }
            var effects: [Effect<Action>] = [
                registerTerminalEffect(
                    .responseCompleted(response),
                    chatClient: chatClient
                ),
                .run { [conversations] _ in
                    await updateConversationState(
                        conversations: conversations,
                        conversationId: response.conversationID,
                        state: .idle
                    )
                }
            ]
            if state.activeConversationId == response.conversationID,
               state.bufferedMessages
               .values
               .contains(where: { $0.conversationId == response.conversationID }) {
                effects.append(.send(.flushBufferedMessages))
            }
            return .merge(effects)

        case let .responseFailed(response):
            if state.activeConversationId == response.conversationID {
                state.mode = .error(errorMessage(response.error))
                state.isFlushInFlight = false
            }
            var effects: [Effect<Action>] = [
                registerTerminalEffect(
                    .responseFailed(response),
                    chatClient: chatClient
                ),
                .run { [conversations] _ in
                    await updateConversationState(
                        conversations: conversations,
                        conversationId: response.conversationID,
                        state: .error(errorMessage(response.error))
                    )
                }
            ]
            if state.activeConversationId == response.conversationID,
               state.bufferedMessages
               .values
               .contains(where: { $0.conversationId == response.conversationID }) {
                effects.append(.send(.flushBufferedMessages))
            }
            return .merge(effects)

        case let .responseCancelled(response):
            if state.activeConversationId == response.conversationID {
                state.mode = .idle
                state.isFlushInFlight = false
            }
            var effects: [Effect<Action>] = [
                registerTerminalEffect(
                    .responseCancelled(response),
                    chatClient: chatClient
                ),
                .run { [conversations] _ in
                    await updateConversationState(
                        conversations: conversations,
                        conversationId: response.conversationID,
                        state: .idle
                    )
                }
            ]
            if state.activeConversationId == response.conversationID,
               state.bufferedMessages
               .values
               .contains(where: { $0.conversationId == response.conversationID }) {
                effects.append(.send(.flushBufferedMessages))
            }
            return .merge(effects)

        case .providerModelListResponse, .unknown:
            return .none
        }
    }

    private func flushEffect(
        conversationId: UUID,
        messages: [ProviderResponseCreateEvent.Message],
        isConnected: Bool
    ) -> Effect<Action> {
        guard messages.isEmpty == false else { return .none }
        return .run { [
            chatClient,
            chatSelection,
            conversations,
            localMessageFacet
        ] send in
            let selectionContext = await chatSelection.llmContext()
            guard let provider = selectionContext.provider else { return }
            let descriptor = ProviderDescriptor(snapshot: provider)
            let selection = selectionContext.selection

            if descriptor.conversationAuthority.isServerBacked == false {
                let request = LocalMessageRequest(
                    descriptor: descriptor,
                    conversationID: conversationId,
                    messages: messages,
                    model: selection?.resourceID ?? "",
                    params: selection?.params,
                    source: .ui
                )

                do {
                    try await localMessageFacet.submit(request)
                    let messageIds = messages.map(\.id)
                    await send(
                        ._localSubmissionFinished(
                            conversationId,
                            messageIds
                        )
                    )
                } catch {
                    let payload = ServerBackedErrorEvent(message: error.localizedDescription)
                    await send(.sessionEvent(.error(payload)))
                    await send(._localSubmissionFailed(conversationId))
                }
                return
            }

            let requiresConnection = chatClient.requiresConnection(descriptor)
            if requiresConnection && isConnected == false {
                return
            }
            await updateConversationState(
                conversations: conversations,
                conversationId: conversationId,
                state: .sending
            )
            let event = ProviderResponseCreateEvent(
                conversation_id: conversationId,
                messages: messages,
                model: selection?.resourceID ?? "",
                params: selection?.params
            )
            do {
                try await chatClient.submit(event, descriptor)
                let currentState: ConversationState?
                do {
                    currentState = try await conversations.snapshot(conversationId)?.state
                } catch {
                    currentState = nil
                }
                if currentState == nil || currentState == .sending {
                    await updateConversationState(
                        conversations: conversations,
                        conversationId: conversationId,
                        state: .streaming
                    )
                }
            } catch {
                let payload = ServerBackedErrorEvent(message: String(describing: error))
                await send(.sessionEvent(.error(payload)))
            }
        }
        .cancellable(id: CancelID.flush(conversationId), cancelInFlight: true)
    }
}

private func registerTerminalEffect(
    _ event: LlmSessionEvent,
    chatClient: ChatClient
) -> Effect<ChatConversationFeature.Action> {
    .run { _ in
        await chatClient.registerTerminalEvent(event)
    }
}

private func errorMessage(_ payload: ServerBackedErrorEvent) -> String {
    let trimmed = payload.message.trimmingCharacters(in: .whitespacesAndNewlines)
    let head = trimmed.isEmpty ? "Unexpected error" : trimmed
    if head.hasSuffix(".") {
        return head
    }
    return "\(head)."
}

private func markActivity(
    conversations: ConversationsClient,
    conversationId: UUID,
    at date: Date
) async {
    do {
        try await conversations.markActivity(conversationId, date)
    } catch {}
}

private func updateConversationState(
    conversations: ConversationsClient,
    conversationId: UUID,
    state: ConversationState
) async {
    do {
        try await conversations.updateState(conversationId, state)
    } catch {}
}

private func acquireSession(
    registry: SessionRegistry,
    factory: LlmCapabilityFactory,
    policy: SessionPolicy,
    descriptor: ProviderDescriptor
) async throws -> (session: LlmSession, key: SessionKey) {
    let key = SessionKey(
        capability: .llm,
        providerID: descriptor.id,
        descriptor: descriptor
    )

    let session = try await registry.acquire(
        key: key,
        create: {
            let capability = try await factory.make(descriptor)
            return LlmSession(
                descriptor: descriptor,
                capability: capability,
                policy: policy
            )
        },
        onTeardown: { session in
            await session.teardown()
        }
    )

    return (session, key)
}

private func withSession<R: Sendable>(
    registry: SessionRegistry,
    factory: LlmCapabilityFactory,
    policy: SessionPolicy,
    descriptor: ProviderDescriptor,
    body: @escaping @Sendable (LlmSession) async throws -> R
) async throws -> R {
    let acquisition = try await acquireSession(
        registry: registry,
        factory: factory,
        policy: policy,
        descriptor: descriptor
    )
    defer {
        Task { await registry.release(key: acquisition.key) }
    }
    return try await body(acquisition.session)
}
