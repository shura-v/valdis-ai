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

        struct PendingHistory: Equatable {
            var id: UUID
            var conversationId: UUID
            var fromSeq: Int?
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
        var pendingHistory: PendingHistory?
        var bufferedMessages: [UUID: BufferedMessage]
        var nextBufferedOrder: Int
        var shouldFlushBufferAfterHistory: Bool
        var awaitingConversationCreation: Set<UUID>
        var hasRequestedPrimarySync: Bool

        init(
            mode: Mode = .idle,
            activeConversationId: UUID? = nil,
            pendingHistory: PendingHistory? = nil,
            bufferedMessages: [UUID: BufferedMessage] = [:],
            nextBufferedOrder: Int = 0,
            shouldFlushBufferAfterHistory: Bool = false,
            awaitingConversationCreation: Set<UUID> = [],
            hasRequestedPrimarySync: Bool = false
        ) {
            self.mode = mode
            self.activeConversationId = activeConversationId
            self.pendingHistory = pendingHistory
            self.bufferedMessages = bufferedMessages
            self.nextBufferedOrder = nextBufferedOrder
            self.shouldFlushBufferAfterHistory = shouldFlushBufferAfterHistory
            self.awaitingConversationCreation = awaitingConversationCreation
            self.hasRequestedPrimarySync = hasRequestedPrimarySync
        }
    }

    enum AgentAction: Equatable {
        case didOpen
        case didClose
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
        case agent(AgentAction)
        case realtimeEvent(RealtimeEventEnvelope)
        case historySequenceResponse(conversationId: UUID, sequence: Int?)
        case flushBufferedMessages
        case delegate(DelegateAction)
        case _conversationCreationFailed(UUID, String)
        case _beginHistoryRequest(conversationId: UUID, shouldFlush: Bool)
        case _didOpenReady
    }

    @Dependency(\.chatRealtime) var chatRealtime
    @Dependency(\.conversations) var conversations
    @Dependency(\.messages) var messages
    @Dependency(\.chatSettings) var chatSettings
    @Dependency(\.chatSelection) var chatSelection
    @Dependency(\.chatWorkflow) var chatWorkflow
    @Dependency(\.date) var date
    @Dependency(\.uuid) var uuid

    private enum CancelID: Hashable {
        case history(UUID)
        case subscription(UUID)
        case flush(UUID)
    }

    var body: some ReducerOf<Self> {
        Reduce { state, action in
            switch action {
            case let .setActiveConversation(id):
                guard state.activeConversationId != id else { return .none }

                let previous = state.activeConversationId
                state.activeConversationId = id
                state.pendingHistory = nil
                state.shouldFlushBufferAfterHistory = false
                var effects: [Effect<Action>] = []
                effects.append(.run { _ in
                    await chatSettings.setActiveConversationId(id)
                })

                if let previous {
                    effects.append(.cancel(id: CancelID.history(previous)))
                    effects.append(.cancel(id: CancelID.subscription(previous)))
                    effects.append(.cancel(id: CancelID.flush(previous)))
                }

                if let id {
                    state.mode = .loading
                    effects.append(subscribeEffect(conversationId: id, after: nil))
                    effects.append(.send(.requestHistory(shouldFlush: false)))
                } else {
                    state.mode = .idle
                    effects.append(
                        .run { _ in
                            await MainActor.run {
                                chatRealtime.send(
                                    ConversationSubscribeEvent(
                                        conversation_id: nil,
                                        after_seq: nil
                                    )
                                )
                            }
                        }
                    )
                }

                return .merge(effects)

            case let .sendText(text):
                let normalized = text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard normalized.isEmpty == false else { return .none }

                var conversationId = state.activeConversationId
                var createdConversationId: UUID?
                if conversationId == nil {
                    let newId = uuid()
                    conversationId = newId
                    state.activeConversationId = newId
                    state.pendingHistory = nil
                    state.shouldFlushBufferAfterHistory = false
                    state.awaitingConversationCreation.insert(newId)
                    createdConversationId = newId
                    // Removed synchronous call to chatSettings.setActiveConversationId(newId)
                }

                guard let conversationId else { return .none }

                state.nextBufferedOrder += 1
                let messageId = uuid()
                let now = date()
                state.bufferedMessages[messageId] = .init(
                    id: messageId,
                    conversationId: conversationId,
                    payload: .init(text: normalized, id: messageId),
                    order: state.nextBufferedOrder,
                    createdAt: now
                )

                let snapshot = MessageSnapshot(
                    id: messageId,
                    conversationId: conversationId,
                    seq: 0,
                    role: .user,
                    text: normalized,
                    createdAt: now,
                    updatedAt: now
                )

                let shouldFlushImmediately = createdConversationId == nil
                return .run { [
                    conversationId,
                    conversationCreationId = createdConversationId,
                    now,
                    snapshot,
                    shouldFlushImmediately
                ] send in
                    if let conversationCreationId {
                        await chatSettings.setActiveConversationId(conversationCreationId)
                        do {
                            try await conversations.createWithId(
                                conversationCreationId,
                                nil,
                                now,
                                .sending
                            )
                        } catch {
                            await send(._conversationCreationFailed(
                                conversationCreationId,
                                String(describing: error)
                            ))
                            return
                        }
                        await MainActor.run {
                            chatRealtime.send(
                                ConversationCreateEvent(conversation_id: conversationCreationId)
                            )
                        }
                    }

                    do {
                        try await messages.upsert(snapshot)
                    } catch {}

                    await markActivity(conversationId: conversationId, at: now)
                    await updateConversationState(conversationId: conversationId, state: .sending)
                    if shouldFlushImmediately {
                        await send(.flushBufferedMessages)
                    }
                }

            case .retryActiveInference:
                guard let conversationId = state.activeConversationId else { return .none }
                guard state.awaitingConversationCreation.contains(conversationId) == false else {
                    return .none
                }
                if state.pendingHistory?.conversationId == conversationId {
                    return .none
                }
                if state.shouldFlushBufferAfterHistory,
                   state.activeConversationId == conversationId {
                    return .none
                }
                let buffered = state.bufferedMessages
                    .values
                    .filter { $0.conversationId == conversationId }
                    .sorted(by: { $0.order < $1.order })
                    .map(\.payload)
                guard buffered.isEmpty == false else { return .none }
                return flushEffect(
                    conversationId: conversationId,
                    messages: buffered
                )

            case let .requestHistory(shouldFlush):
                guard let conversationId = state.activeConversationId else {
                    if shouldFlush {
                        return .send(.flushBufferedMessages)
                    }
                    return .none
                }
                return .run { send in
                    let isConnected = await MainActor.run {
                        chatRealtime.connectionState() == .connected
                    }
                    guard isConnected else {
                        if shouldFlush {
                            await send(.flushBufferedMessages)
                        }
                        return
                    }
                    await send(._beginHistoryRequest(
                        conversationId: conversationId,
                        shouldFlush: shouldFlush
                    ))
                }
                .cancellable(id: CancelID.history(conversationId), cancelInFlight: true)

            case .agent(.didOpen):
                return .run { send in
                    let isConnected = await MainActor.run {
                        chatRealtime.connectionState() == .connected
                    }
                    guard isConnected else { return }
                    await send(._didOpenReady)
                }

            case .agent(.didClose):
                if let active = state.activeConversationId {
                    let cancelEffects: [Effect<Action>] = [
                        .cancel(id: CancelID.history(active)),
                        .cancel(id: CancelID.subscription(active)),
                        .cancel(id: CancelID.flush(active))
                    ]
                    state.pendingHistory = nil
                    state.shouldFlushBufferAfterHistory = false
                    state.mode = .idle
                    state.hasRequestedPrimarySync = false
                    return .merge(cancelEffects)
                }
                state.pendingHistory = nil
                state.shouldFlushBufferAfterHistory = false
                state.mode = .idle
                state.hasRequestedPrimarySync = false
                return .none

            case let .realtimeEvent(event):
                return handleRealtime(event: event, state: &state)

            case let .historySequenceResponse(conversationId, sequence):
                guard state.activeConversationId == conversationId else { return .none }
                let subscribe = subscribeEffect(conversationId: conversationId, after: sequence)
                if let pending = state.pendingHistory,
                   pending.conversationId == conversationId,
                   pending.fromSeq == sequence {
                    return subscribe
                }

                let requestId = uuid()
                state.pendingHistory = .init(
                    id: requestId,
                    conversationId: conversationId,
                    fromSeq: sequence
                )
                state.mode = .loading
                return .merge([
                    subscribe,
                    historyRequestEffect(
                        conversationId: conversationId,
                        requestId: requestId,
                        sequence: sequence
                    )
                ])

            case let ._beginHistoryRequest(conversationId, shouldFlush):
                guard state.activeConversationId == conversationId else { return .none }
                state.shouldFlushBufferAfterHistory = shouldFlush
                let pendingIds = Set(
                    state.bufferedMessages
                        .values
                        .filter { $0.conversationId == conversationId }
                        .map(\.id)
                )
                return .run { send in
                    let sequence: Int?
                    do {
                        sequence = try await messages.highestAcknowledgedSequence(
                            conversationId,
                            pendingIds
                        )
                    } catch {
                        sequence = nil
                    }
                    await send(.historySequenceResponse(
                        conversationId: conversationId,
                        sequence: sequence
                    ))
                }
                .cancellable(id: CancelID.history(conversationId), cancelInFlight: true)

            case ._didOpenReady:
                var effects: [Effect<Action>] = state.awaitingConversationCreation.map { conversationId in
                    .run { _ in
                        await MainActor.run {
                            chatRealtime.send(
                                ConversationCreateEvent(conversation_id: conversationId)
                            )
                        }
                    }
                }
                if state.hasRequestedPrimarySync == false {
                    state.hasRequestedPrimarySync = true
                    effects.append(.send(.delegate(.requestPrimarySync)))
                }
                effects.append(.send(.requestHistory(shouldFlush: true)))
                effects.append(.send(.flushBufferedMessages))
                return .merge(effects)

            case .flushBufferedMessages:
                let groups = Dictionary(grouping: state.bufferedMessages.values, by: \.conversationId)
                var effects: [Effect<Action>] = []
                for (conversationId, messages) in groups {
                    guard state.awaitingConversationCreation.contains(conversationId) == false else { continue }
                    if state.pendingHistory?.conversationId == conversationId {
                        continue
                    }
                    if state.shouldFlushBufferAfterHistory,
                       state.activeConversationId == conversationId {
                        continue
                    }
                    let sorted = messages.sorted(by: { $0.order < $1.order })
                    guard sorted.isEmpty == false else { continue }
                    effects.append(
                        flushEffect(
                            conversationId: conversationId,
                            messages: sorted.map(\.payload)
                        )
                    )
                }
                return .merge(effects)

            case .delegate:
                return .none

            case let ._conversationCreationFailed(conversationId, message):
                state.awaitingConversationCreation.remove(conversationId)
                state.bufferedMessages = state.bufferedMessages.filter { $0.value.conversationId != conversationId }
                if state.activeConversationId == conversationId {
                    state.activeConversationId = nil
                    state.mode = .error(message)
                    return .run { _ in
                        await chatSettings.setActiveConversationId(nil)
                    }
                }
                return .none
            }
        }
    }

    private func subscribeEffect(conversationId: UUID, after: Int?) -> Effect<Action> {
        .run { _ in
            await MainActor.run {
                chatRealtime.send(
                    ConversationSubscribeEvent(
                        conversation_id: conversationId,
                        after_seq: after
                    )
                )
            }
        }
        .cancellable(id: CancelID.subscription(conversationId), cancelInFlight: true)
    }

    private func historyRequestEffect(
        conversationId: UUID,
        requestId: UUID,
        sequence: Int?
    ) -> Effect<Action> {
        .run { _ in
            await MainActor.run {
                chatRealtime.send(
                    ConversationHistoryRequestEvent(
                        request_id: requestId,
                        conversation_id: conversationId,
                        since_seq: sequence
                    )
                )
            }
        }
        .cancellable(id: CancelID.history(conversationId), cancelInFlight: true)
    }

    private func handleRealtime(event: RealtimeEventEnvelope, state: inout State) -> Effect<Action> {
        switch event.type {
        case .conversationCreated:
            guard let created = event.decode(ConversationCreatedEvent.self) else { return .none }
            state.awaitingConversationCreation.remove(created.conversation_id)

            var effects: [Effect<Action>] = []
            var actions: [Action] = []
            if let dto = created.conversation {
                effects.append(
                    .run { _ in
                        try? await conversations.importConversations([dto])
                    }
                )
                actions.append(
                    .delegate(
                        .conversationEvent(.created(ChatListFeature.ConversationSummary(dto)))
                    )
                )
            } else {
                actions.append(.delegate(.conversationEvent(.created(nil))))
            }

            let buffered = state.bufferedMessages.values.filter { $0.conversationId == created.conversation_id }
            if state.activeConversationId == nil {
                state.activeConversationId = created.conversation_id
                effects.append(.run { _ in
                    await chatSettings.setActiveConversationId(created.conversation_id)
                })
                state.mode = buffered.isEmpty ? .loading : .idle
                effects.append(subscribeEffect(conversationId: created.conversation_id, after: nil))
                actions.append(.requestHistory(shouldFlush: false))
            } else if state.activeConversationId == created.conversation_id {
                state.mode = buffered.isEmpty ? .loading : .idle
                state.pendingHistory = nil
                effects.append(subscribeEffect(conversationId: created.conversation_id, after: nil))
                actions.append(.requestHistory(shouldFlush: false))
            }

            actions.append(.flushBufferedMessages)
            if actions.isEmpty == false {
                effects.append(sendSequentially(actions))
            }
            return .merge(effects)

        case .conversationUpdated:
            guard let updated = event.decode(ConversationUpdatedEvent.self) else { return .none }
            return .merge([
                .run { _ in
                    try? await conversations.importConversations([updated.conversation])
                },
                .send(
                    .delegate(
                        .conversationEvent(.updated(ChatListFeature.ConversationSummary(updated.conversation)))
                    )
                )
            ])

        case .conversationDeleted:
            guard let deleted = event.decode(ConversationDeletedEvent.self) else { return .none }
            state.awaitingConversationCreation.remove(deleted.conversation_id)
            state.bufferedMessages = state.bufferedMessages.filter { $0.value.conversationId != deleted.conversation_id }
            if state.activeConversationId == deleted.conversation_id {
                state.activeConversationId = nil
                state.mode = .idle
                return .merge([
                    .run { _ in
                        try? await conversations.setDeletionState(true, [deleted.conversation_id])
                        try? await messages.deleteConversation(deleted.conversation_id)
                    },
                .send(
                    .delegate(
                        .conversationEvent(.deleted(deleted.conversation_id))
                    )
                ),
                    .run { _ in
                        await chatSettings.setActiveConversationId(nil)
                    }
                ])
            }
            return .merge([
                .run { _ in
                    try? await conversations.setDeletionState(true, [deleted.conversation_id])
                    try? await messages.deleteConversation(deleted.conversation_id)
                },
                .send(
                    .delegate(
                        .conversationEvent(.deleted(deleted.conversation_id))
                    )
                )
            ])

        case .conversationListResponse:
            guard let response = event.decode(ConversationListResponseEvent.self) else { return .none }
            return .merge([
                .run { _ in
                    try? await conversations.importConversations(response.conversations)
                },
                .send(
                    .delegate(
                        .listResponse(
                            .init(
                                requestId: response.request_id,
                                conversations: response.conversations
                            )
                        )
                    )
                )
            ])

        case .conversationHistoryResponse:
            guard let response = event.decode(ConversationHistoryResponseEvent.self) else { return .none }
            guard let pending = state.pendingHistory, pending.id == response.request_id else { return .none }
            state.pendingHistory = nil
            if response.conversation_id == state.activeConversationId {
                state.mode = .idle
            }
            let deliveredIds = Set(response.messages.map(\.id))
            if deliveredIds.isEmpty == false {
                state.bufferedMessages = state.bufferedMessages.filter { deliveredIds.contains($0.key) == false }
            }

            let persistEffect = Effect<Action>.run { _ in
                try? await messages.importMessages(response.messages)
            }

            if state.shouldFlushBufferAfterHistory {
                state.shouldFlushBufferAfterHistory = false
                return .merge([
                    persistEffect,
                    .send(.flushBufferedMessages)
                ])
            }
            return persistEffect

        case .conversationMessageCreated:
            guard let created = event.decode(ConversationMessageCreatedEvent.self) else { return .none }
            state.bufferedMessages.removeValue(forKey: created.message.id)
            return .merge([
                .run { _ in
                    try? await messages.importMessages([created.message])
                },
                .run { _ in
                    await markActivity(
                        conversationId: created.conversation_id,
                        at: created.message.updated_at
                    )
                }
            ])

        case .conversationMessageUpdated:
            guard let updated = event.decode(ConversationMessageUpdatedEvent.self) else { return .none }
            return .merge([
                .run { _ in
                    try? await messages.importMessages([updated.message])
                },
                .run { _ in
                    await markActivity(
                        conversationId: updated.conversation_id,
                        at: updated.message.updated_at
                    )
                }
            ])

        case .conversationMessageIgnored:
            guard let ignored = event.decode(ConversationMessageIgnoredEvent.self) else { return .none }
            state.bufferedMessages.removeValue(forKey: ignored.message_id)
            return .send(.flushBufferedMessages)

        case .error:
            guard let errorEvent = event.decode(ErrorEvent.self) else { return .none }
            return handleError(errorEvent, state: &state)

        default:
            return .none
        }
    }

    private func handleError(_ error: ErrorEvent, state: inout State) -> Effect<Action> {
        if error.error.details["type"] == RealtimeEventType.conversationListRequest.rawValue,
           let requestIdString = error.error.details["request_id"],
           let requestId = UUID(uuidString: requestIdString) {
            return .send(
                .delegate(
                    .listError(
                        .init(
                            requestId: requestId,
                            message: errorMessage(error.error),
                            type: RealtimeEventType.conversationListRequest.rawValue
                        )
                    )
                )
            )
        }

        if let requestIdString = error.error.details["request_id"],
           let requestId = UUID(uuidString: requestIdString),
           let pending = state.pendingHistory,
           requestId == pending.id,
           error.error.details["type"] == RealtimeEventType.conversationHistoryRequest.rawValue {
            state.pendingHistory = nil
            if pending.conversationId == state.activeConversationId {
                state.mode = .error(errorMessage(error.error))
            }
            if state.shouldFlushBufferAfterHistory {
                state.shouldFlushBufferAfterHistory = false
                return .send(.flushBufferedMessages)
            }
            return .none
        }

        if let type = error.error.details["type"],
           type == RealtimeEventType.conversationCreate.rawValue,
           let conversationIdString = error.error.details["conversation_id"],
           let conversationId = UUID(uuidString: conversationIdString) {
            state.awaitingConversationCreation.remove(conversationId)
            state.bufferedMessages = state.bufferedMessages.filter { $0.value.conversationId != conversationId }
            if state.activeConversationId == conversationId {
                state.activeConversationId = nil
                state.mode = .error(errorMessage(error.error))
                return .run { _ in
                    await chatSettings.setActiveConversationId(nil)
                }
            }
            return .none
        }

        if state.mode == .loading {
            state.mode = .error(errorMessage(error.error))
        }
        return .none
    }

    private func flushEffect(
        conversationId: UUID,
        messages: [ProviderResponseCreateEvent.Message]
    ) -> Effect<Action> {
        guard messages.isEmpty == false else { return .none }
        return .run { _ in
            let requiresConnection = await chatWorkflow.requiresConnection()
            let isConnected = await MainActor.run { chatRealtime.connectionState() == .connected }
            if requiresConnection && isConnected == false {
                return
            }
            let selection = await chatSelection.llmSelection()
            await updateConversationState(conversationId: conversationId, state: .sending)
            let event = ProviderResponseCreateEvent(
                conversation_id: conversationId,
                messages: messages,
                model: selection?.resourceID ?? "",
                params: selection?.params
            )
            await chatWorkflow.submit(event)
        }
        .cancellable(id: CancelID.flush(conversationId), cancelInFlight: true)
    }

    private func errorMessage(_ payload: RealtimeErrorPayload) -> String {
        let trimmed = payload.message.trimmingCharacters(in: .whitespacesAndNewlines)
        let head = trimmed.isEmpty ? "Unexpected error" : trimmed
        if head.hasSuffix(".") {
            return head
        }
        return "\(head)."
    }

    private func markActivity(conversationId: UUID, at date: Date) async {
        do {
            try await conversations.markActivity(conversationId, date)
        } catch {}
    }

    private func updateConversationState(conversationId: UUID, state: ConversationState) async {
        do {
            try await conversations.updateState(conversationId, state)
        } catch {}
    }

    private func sendSequentially(_ actions: [Action]) -> Effect<Action> {
        guard let first = actions.first else { return .none }
        return actions
            .dropFirst()
            .reduce(.send(first)) { partial, action in
                .concatenate(partial, .send(action))
            }
    }
}
