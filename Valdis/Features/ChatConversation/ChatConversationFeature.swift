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

        enum ConnectionState: Equatable {
            case idle
            case connecting
            case connected
            case failed
        }

        struct BufferedMessage: Equatable {
            var id: UUID
            var conversationId: UUID
            var payload: ConversationItemsCreateEvent.Item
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
        var connectionState: ConnectionState

        init(
            mode: Mode = .idle,
            activeConversationId: UUID? = nil,
            activeDescriptor: ProviderDescriptor? = nil,
            bufferedMessages: [UUID: BufferedMessage] = [:],
            nextBufferedOrder: Int = 0,
            isSessionConnected: Bool = false,
            hasRequestedPrimarySync: Bool = false,
            isFlushInFlight: Bool = false,
            connectionState: ConnectionState? = nil
        ) {
            self.mode = mode
            self.activeConversationId = activeConversationId
            self.activeDescriptor = activeDescriptor
            self.bufferedMessages = bufferedMessages
            self.nextBufferedOrder = nextBufferedOrder
            self.isSessionConnected = isSessionConnected
            self.hasRequestedPrimarySync = hasRequestedPrimarySync
            self.isFlushInFlight = isFlushInFlight
            if let connectionState {
                self.connectionState = connectionState
                if connectionState == .connected {
                    self.isSessionConnected = true
                }
            } else {
                self.connectionState = isSessionConnected ? .connected : .idle
            }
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
        case history(UUID, HistoryObservationEvent)
        case _startSession(
            conversationId: UUID,
            descriptor: ProviderDescriptor,
            startup: SessionStartup?
        )
        case _localSubmissionFinished(UUID, [UUID])
        case _serverSubmissionFinished(UUID, [UUID])
        case _flushDeferred(UUID)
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

    @Dependency(\.chatSettings) var chatSettings
    @Dependency(\.chatSelection) var chatSelection
    @Dependency(\.chat) var chatClient
    @Dependency(\.date) var date
    @Dependency(\.uuid) var uuid
    @Dependency(\.legacyCapabilitySessions) var capabilitySessions
    @Dependency(\.localMessageFacet) var localMessageFacet
    @Dependency(\.serverBackedMessageFacet) var serverBackedMessageFacet
    @Dependency(\.history) var history

    private enum CancelID: Hashable {
        case sessionStream
        case flush(UUID)
        case history(UUID)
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
                if id == nil {
                    state.connectionState = .idle
                } else if shouldBootstrap {
                    state.connectionState = .connecting
                }

                var effects: [Effect<Action>] = [
                    .run { [chatSettings] _ in
                        await chatSettings.setActiveConversationId(id)
                    }
                ]

                if let previousConversationId {
                    effects.append(.cancel(id: CancelID.flush(previousConversationId)))
                    effects.append(.cancel(id: CancelID.history(previousConversationId)))
                }

                effects.append(.cancel(id: CancelID.sessionStream))

                if let id, shouldBootstrap {
                    effects.append(historyObservationEffect(conversationId: id))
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
                    state.connectionState = .connecting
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

                let resolvedConversationID = conversationId
                let createdConversationID = createdConversationId
                let timestamp = now

                var effects: [Effect<Action>] = []

                effects.append(
                    .run { [
                        chatSettings,
                        chatSelection,
                        timestamp,
                        serverBackedMessageFacet,
                        resolvedConversationID,
                        messageId,
                        normalized
                    ] send in
                        if let createdConversationID {
                            await chatSettings.setActiveConversationId(createdConversationID)
                        }

                        let selectionContext = await chatSelection.llmContext()
                        guard let provider = selectionContext.provider else {
                            let payload = RealtimeErrorPayload(
                                message: "Missing provider descriptor"
                            )
                            await send(.sessionEvent(.error(payload)))
                            return
                        }

                        let descriptor = ProviderDescriptor(snapshot: provider)
                        let authority = descriptor.conversationAuthority

                        if authority.isServerBacked {
                            let stageRequest = ServerBackedMessageStageRequest(
                                descriptor: descriptor,
                                conversationID: resolvedConversationID,
                                messageID: messageId,
                                text: normalized,
                                createdAt: timestamp,
                                isNewConversation: createdConversationID != nil
                            )

                            do {
                                try await serverBackedMessageFacet.stage(stageRequest)
                            } catch {
                                if let createdConversationID {
                                    await send(
                                        ._conversationCreationFailed(
                                            createdConversationID,
                                            String(describing: error)
                                        )
                                    )
                                }
                                return
                            }
                        }

                        if let createdConversationID {
                            let startup = SessionStartup(
                                queueOperations: [],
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
                        items: buffered,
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
                    items: messages.map(\.payload),
                    isConnected: state.isSessionConnected
                )

            case .delegate:
                return .none

            case let .history(conversationId, event):
                guard state.activeConversationId == conversationId else { return .none }
                switch event {
                case .willHydrate:
                    state.mode = .loading
                    return .none

                case .didHydrate:
                    if case .error = state.mode {
                        // Preserve error state until an explicit retry.
                    } else {
                        state.mode = .idle
                    }
                    // We intentionally do not replay temp messages on hydrate.
                    // Normal flush effects resume after the history barrier drops.
                    // Pending temps are submitted exactly once if the flush is still active;
                    // if the effect was cancelled or the user left, temps remain pending
                    // and will be retried on the next flush.
                    return .none

                case let .event(historyEvent):
                    if case .error = state.mode {
                        // Keep displaying the error unless a new hydrate occurs.
                        return .none
                    }
                    switch historyEvent {
                    case .failure(let error):
                        state.mode = .error(error.message)
                    case .mutation, .cursorAdvanced, .completed:
                        break
                    }
                    return .none

                case let .failed(error):
                    state.mode = .error(error.message)
                    return .none

                case .completed:
                    return .none
                }

            case let .sessionEvent(event):
                return handleSessionEvent(event, state: &state)

            case let ._startSession(conversationId, descriptor, startup):
                guard state.activeConversationId == conversationId else { return .none }
                if state.activeDescriptor != descriptor {
                    state.hasRequestedPrimarySync = false
                }
                state.activeDescriptor = descriptor
                state.connectionState = .connecting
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

            case let ._serverSubmissionFinished(conversationId, messageIds):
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

            case let ._flushDeferred(conversationId):
                if state.activeConversationId == conversationId {
                    state.isFlushInFlight = false
                }
                return .none

            case ._localSubmissionFailed(_):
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
                    state.connectionState = .failed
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
                let payload = RealtimeErrorPayload(message: "Missing provider descriptor")
                await send(.sessionEvent(.error(payload)))
            }
        }
    }

    private func historyObservationEffect(conversationId: UUID) -> Effect<Action> {
        .run { [history] send in
            let events = history.observeConversation(conversationId)
            await withTaskGroup(of: Void.self) { group in
                group.addTask {
                    for await event in events {
                        guard Task.isCancelled == false else { break }
                        await send(.history(conversationId, event))
                    }
                }
                group.addTask {
                    await history.syncConversation(conversationId)
                }
                await group.waitForAll()
            }
        }
        .cancellable(id: CancelID.history(conversationId), cancelInFlight: true)
    }

    private func sessionSubscriptionEffect(
        conversationId _: UUID,
        descriptor: ProviderDescriptor,
        startup: SessionStartup?
    ) -> Effect<Action> {
        let startupOperations = startup?.queueOperations ?? []
        let recovery = startup?.recovery
        return .run { [capabilitySessions] send in
            do {
                let session = try await capabilitySessions.llmSession()

                do {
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
                        guard Task.isCancelled == false else { break }
                        await send(.sessionEvent(event))
                    }
                } catch is CancellationError {
                } catch {
                    if let recovery {
                        await send(
                            ._conversationCreationFailed(
                                recovery.conversationId,
                                "No response from server"
                            )
                        )
                    } else {
                        let payload = RealtimeErrorPayload(message: String(describing: error))
                        await send(.sessionEvent(.error(payload)))
                    }
                }
            } catch is CancellationError {
            } catch {
                if let recovery {
                    await send(
                        ._conversationCreationFailed(
                            recovery.conversationId,
                            "No response from server"
                        )
                    )
                } else {
                    let payload = RealtimeErrorPayload(message: "No response from server")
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
            state.connectionState = .connected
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
            return .merge(effects)

        case .disconnected:
            state.isSessionConnected = false
            state.hasRequestedPrimarySync = false
            state.mode = .idle
            state.isFlushInFlight = false
            state.connectionState = .connecting
            return .none

        case let .error(payload):
            guard state.activeConversationId != nil else { return .none }
            let normalizedErrorMessage = payload.message.trimmingCharacters(in: .whitespacesAndNewlines)
            if normalizedErrorMessage.caseInsensitiveCompare("Session cancelled") == .orderedSame {
                state.isSessionConnected = false
                state.hasRequestedPrimarySync = false
                state.mode = .idle
                state.isFlushInFlight = false
                state.connectionState = .connecting
                return .none
            }
            state.isSessionConnected = false
            state.hasRequestedPrimarySync = false
            state.mode = .error(errorMessage(payload))
            state.isFlushInFlight = false
            state.connectionState = .failed
            return .none

        case let .conversationCreated(event):
            if state.activeConversationId == event.conversationID {
                state.mode = .idle
                state.isFlushInFlight = false
            }
            return .run { [serverBackedMessageFacet] _ in
                await serverBackedMessageFacet.handleConversationCreated(event)
            }

        case let .conversationUpdated(event):
            return .run { [serverBackedMessageFacet] _ in
                await serverBackedMessageFacet.handleConversationUpdated(event)
            }

        case let .conversationDeleted(event):
            if state.activeConversationId == event.conversationID {
                state.mode = .idle
                state.isFlushInFlight = false
            }
            state.bufferedMessages = state.bufferedMessages.filter { _, buffered in
                buffered.conversationId != event.conversationID
            }
            return .run { [serverBackedMessageFacet] _ in
                await serverBackedMessageFacet.handleConversationDeleted(event)
            }

       case let .conversationItemAdded(item):
           state.bufferedMessages = state.bufferedMessages.filter { _, buffered in
               buffered.conversationId != item.conversationID
           }
           if state.activeConversationId == item.conversationID,
              state.mode != .idle {
               state.mode = .idle
           }
            var effects: [Effect<Action>] = []
            if item.role == .user,
               let descriptor = state.activeDescriptor,
               descriptor.conversationAuthority.isServerBacked {
                effects.append(
                    .run { [chatClient] _ in
                        await chatClient.cancelActive(
                            item.conversationID,
                            nil
                        )
                    }
                )
            }

            effects.append(
                .run { [serverBackedMessageFacet] _ in
                    await serverBackedMessageFacet.handleMessageCreated(item)
                }
            )

            return .merge(effects)

        case let .responseCreated(response):
            if state.activeConversationId == response.conversationID {
                state.mode = .idle
            }
            return .none

        case let .responseCompleted(response):
            if state.activeConversationId == response.conversationID {
                state.mode = .idle
                state.isFlushInFlight = false
            }
            var effects: [Effect<Action>] = [
                registerTerminalEffect(
                    .responseCompleted(response),
                    chatClient: chatClient
                )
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
                )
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
                )
            ]
            if state.activeConversationId == response.conversationID,
               state.bufferedMessages
               .values
               .contains(where: { $0.conversationId == response.conversationID }) {
                effects.append(.send(.flushBufferedMessages))
            }
            return .merge(effects)

        case .providerTagsResponse, .unknown:
            return .none
        }
    }

    private func flushEffect(
        conversationId: UUID,
        items: [ConversationItemsCreateEvent.Item],
        isConnected: Bool
    ) -> Effect<Action> {
        guard items.isEmpty == false else { return .none }
        return .run { [
            chatClient,
            chatSelection,
            localMessageFacet,
            serverBackedMessageFacet,
            uuid
        ] send in
            let selectionContext = await chatSelection.llmContext()
            guard let provider = selectionContext.provider else { return }
            let descriptor = ProviderDescriptor(snapshot: provider)
            let selection = selectionContext.selection

            if descriptor.conversationAuthority.isServerBacked == false {
                let request = LocalMessageRequest(
                    descriptor: descriptor,
                    conversationID: conversationId,
                    items: items,
                    model: selection?.resourceID ?? "",
                    params: selection?.params,
                    source: .ui
                )

                do {
                    try await localMessageFacet.submit(request)
                    let messageIds = items.map(\.id)
                    await send(
                        ._localSubmissionFinished(
                            conversationId,
                            messageIds
                        )
                    )
                } catch {
                    let payload = RealtimeErrorPayload(message: error.localizedDescription)
                    await send(.sessionEvent(.error(payload)))
                    await send(._localSubmissionFailed(conversationId))
                }
                return
            }

            let requiresConnection = chatClient.requiresConnection(descriptor)
            if requiresConnection && isConnected == false {
                await send(._flushDeferred(conversationId))
                return
            }
            let requestID = items.first?.id ?? uuid.next()
            let submitRequest = ServerBackedMessageSubmitRequest(
                descriptor: descriptor,
                conversationID: conversationId,
                requestID: requestID,
                items: items,
                model: selection?.resourceID ?? "",
                params: selection?.params
            )
            do {
                let result = try await serverBackedMessageFacet.submit(submitRequest)
                await send(
                    ._serverSubmissionFinished(
                        conversationId,
                        result.messageIDs
                    )
                )
            } catch {
                let payload = RealtimeErrorPayload(message: String(describing: error))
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

private func errorMessage(_ payload: RealtimeErrorPayload) -> String {
    let trimmed = payload.message.trimmingCharacters(in: .whitespacesAndNewlines)
    let head = trimmed.isEmpty ? "Unexpected error" : trimmed
    if head.hasSuffix(".") {
        return head
    }
    return "\(head)."
}
