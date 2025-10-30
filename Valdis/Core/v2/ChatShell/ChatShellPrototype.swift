import ComposableArchitecture
import Foundation
import Logging

@Reducer
struct ChatShellPrototype {
    @ObservableState
    struct State: Equatable {
        var conversationID: UUID?
        var historyCursor: HistorySyncCursor
        var historyEvents: [HistorySyncEvent]
        var historyError: HistorySyncError?
        var isHistoryAttached: Bool
        var isHistoryStreaming: Bool
        var historyProjection: ChatHistoryProjection
        var pendingCursor: HistorySyncCursor?

        init(
            conversationID: UUID? = nil,
            historyCursor: HistorySyncCursor = HistorySyncCursor(),
            historyEvents: [HistorySyncEvent] = [],
            historyError: HistorySyncError? = nil,
            isHistoryAttached: Bool = false,
            isHistoryStreaming: Bool = false,
            historyProjection: ChatHistoryProjection = ChatHistoryProjection(),
            pendingCursor: HistorySyncCursor? = nil
        ) {
            self.conversationID = conversationID
            self.historyCursor = historyCursor
            self.historyEvents = historyEvents
            self.historyError = historyError
            self.isHistoryAttached = isHistoryAttached
            self.isHistoryStreaming = isHistoryStreaming
            self.historyProjection = historyProjection
            self.pendingCursor = pendingCursor
        }
    }

    @CasePathable
    enum Action: Equatable {
        case attach(conversationID: UUID, descriptor: ProviderDescriptor)
        case detach
        case historyCursorLoaded(HistorySyncCursor)
        case historyHydrateResponse(TaskResult<[HistorySyncEvent]>)
        case historyEvent(HistorySyncEvent)
        case historyStreamCompleted
    }

    @Dependency(\.historyProviderFactory) var historyProviderFactory
    @Dependency(\.historySyncStateClient) var historySyncStateClient: any HistorySyncStateClientType

    private let logger: Logger
    private let nullIdentifierString = "00000000-0000-0000-0000-000000000000"

    init(logger: Logger = Logger(label: "ChatShellPrototype")) {
        self.logger = logger
    }

    private enum CancelID: Hashable {
        case history(UUID)
        case historyPersistence(UUID)
    }

    var body: some ReducerOf<Self> {
        Reduce { state, action in
            switch action {
            case let .attach(conversationID, descriptor):
                var effects: [Effect<Action>] = []
                let previousConversationID = state.conversationID
                let isReattachingSameConversation = previousConversationID == conversationID


                if let previous = previousConversationID {
                    effects.append(.cancel(id: CancelID.history(previous)))
                    effects.append(.cancel(id: CancelID.historyPersistence(previous)))
                }

                state.conversationID = conversationID
                state.historyCursor = HistorySyncCursor()
                state.historyEvents.removeAll()
                state.historyError = nil
                state.isHistoryAttached = true
                state.isHistoryStreaming = true
                if isReattachingSameConversation == false {
                    state.pendingCursor = nil
                }

                let historySyncStateClient = historySyncStateClient
                let historyProviderFactory = historyProviderFactory

                effects.append(
                    .run { [conversationID] send in
                        let cursor = await historySyncStateClient.loadCursor(for: conversationID)
                        guard Task.isCancelled == false else { return }
                        await send(.historyCursorLoaded(cursor))

                        let provider: any HistoryProvider
                        do {
                            provider = try await historyProviderFactory.make(conversationID, descriptor)
                            guard Task.isCancelled == false else { return }
                        } catch {
                            guard Task.isCancelled == false else { return }
                            await send(.historyHydrateResponse(.failure(error)))
                            return
                        }

                        do {
                            let events = try await provider.hydrate(since: cursor)
                            guard Task.isCancelled == false else { return }
                            await send(.historyHydrateResponse(.success(events)))
                        } catch {
                            guard Task.isCancelled == false else { return }
                            await send(.historyHydrateResponse(.failure(error)))
                            return
                        }

                        let stream = await provider.events()
                        guard Task.isCancelled == false else { return }
                        for await event in stream {
                            guard Task.isCancelled == false else { return }
                            await send(.historyEvent(event))
                        }
                        guard Task.isCancelled == false else { return }
                        await send(.historyStreamCompleted)
                    }
                    .cancellable(id: CancelID.history(conversationID), cancelInFlight: true)
                )

                return .merge(effects)

            case .detach:
                guard let conversationID = state.conversationID else {
                    return .none
                }

                state.conversationID = nil
                state.historyCursor = HistorySyncCursor()
                state.historyEvents.removeAll()
                state.historyError = nil
                state.isHistoryAttached = false
                state.isHistoryStreaming = false
                state.pendingCursor = nil

                return .merge([
                    .cancel(id: CancelID.history(conversationID)),
                    .cancel(id: CancelID.historyPersistence(conversationID))
                ])

            case let .historyCursorLoaded(cursor):
                state.historyCursor = cursor
                return .none

            case let .historyHydrateResponse(result):
                switch result {
                case let .success(events):
                    let orderedEvents: [HistorySyncEvent] = events.sortedForHydration()
                    return processHydrationEvents(orderedEvents, state: &state)

                case let .failure(error):
                    state.isHistoryStreaming = false
                    state.historyError = HistorySyncError(message: String(describing: error))
                    if let conversationID = state.conversationID {
                        return .cancel(id: CancelID.history(conversationID))
                    }
                    return .none
                }

            case let .historyEvent(event):
                if state.isHistoryStreaming == false {
                    switch event {
                    case .failure, .completed:
                        break
                    case .mutation, .cursorAdvanced:
                        return .none
                    }
                }
                return processLiveEvent(event, state: &state)

            case .historyStreamCompleted:
                state.isHistoryStreaming = false
                return .none
            }
        }
    }
}

private extension ChatShellPrototype {
    func processHydrationEvents(
        _ events: [HistorySyncEvent],
        state: inout State
    ) -> Effect<Action> {
        let flattenedEvents = events.flatteningSnapshotBatches()
        guard flattenedEvents.isEmpty == false else { return .none }

        var filteredEvents: [HistorySyncEvent] = []
        var greatestCursor = state.historyCursor
        let historySyncStateClient = historySyncStateClient
        let conversationID = state.conversationID
        var effects: [Effect<Action>] = []
        var lastCursor: HistorySyncCursor?
        let pendingCursorBeforeHydration = state.pendingCursor
        var shouldClearPendingCursor = false
        var didConfirmPendingCursor = false

        for event in flattenedEvents {
            switch event {
            case let .cursorAdvanced(cursor):
                guard greatestCursor.isLexicographicallyBefore(cursor) else { continue }

                greatestCursor = cursor
                filteredEvents.append(.cursorAdvanced(cursor))
                state.historyCursor = cursor
                lastCursor = cursor

                if let pendingCursorBeforeHydration,
                   cursor == pendingCursorBeforeHydration {
                    didConfirmPendingCursor = true
                }

            case let .failure(error):
                let wasStreaming = state.isHistoryStreaming
                if wasStreaming == false, state.historyError != nil {
                    continue
                }

                filteredEvents.append(.failure(error))
                state.historyError = error
                state.isHistoryStreaming = false
                shouldClearPendingCursor = true

                if let conversationID, wasStreaming {
                    effects.append(.cancel(id: CancelID.history(conversationID)))
                    effects.append(
                        .run { send in
                            await send(.historyStreamCompleted)
                        }
                    )
                }

            case .completed:
                guard state.isHistoryStreaming else { continue }

                filteredEvents.append(.completed)
                state.isHistoryStreaming = false

            case .mutation:
                filteredEvents.append(event)
            }
        }

        guard filteredEvents.isEmpty == false else {
            if effects.isEmpty {
                return .none
            }
            return .merge(effects)
        }

        state.historyEvents.append(contentsOf: filteredEvents)
        state.historyProjection.apply(filteredEvents)

        if let conversationID, let cursor = lastCursor {
            effects.append(
                .run { _ in
                    try await historySyncStateClient.saveCursor(cursor, for: conversationID)
                }
                .cancellable(id: CancelID.historyPersistence(conversationID))
            )
        }

        if shouldClearPendingCursor {
            state.pendingCursor = nil
        } else if let pendingBefore = pendingCursorBeforeHydration {
            state.pendingCursor = didConfirmPendingCursor ? nil : pendingBefore
        }

        if effects.isEmpty {
            return .none
        }

        return .merge(effects)
    }

    func processLiveEvent(
        _ event: HistorySyncEvent,
        state: inout State
    ) -> Effect<Action> {
        let flattenedEvents = event.flatteningSnapshotBatches()

        guard flattenedEvents.count > 1 else {
            guard let single = flattenedEvents.first else { return .none }
            return processSingleLiveEvent(single, state: &state)
        }

        var effects: [Effect<Action>] = []
        for nested in flattenedEvents {
            let effect = processSingleLiveEvent(nested, state: &state)
            if case .none = effect {
                continue
            }
            effects.append(effect)
        }

        if effects.isEmpty {
            return .none
        }

        return .merge(effects)
    }

    private func processSingleLiveEvent(
        _ event: HistorySyncEvent,
        state: inout State
    ) -> Effect<Action> {
        switch event {
        case let .cursorAdvanced(cursor):
            if cursor == state.historyCursor || cursor.isLexicographicallyBefore(state.historyCursor) {
                logIgnoredLiveCursor(cursor, reason: "at_or_before_confirmed", state: state)
                return .none
            }

            if let pending = state.pendingCursor,
               cursor == pending || cursor.isLexicographicallyBefore(pending) {
                logIgnoredLiveCursor(cursor, reason: "at_or_before_pending", state: state)
                return .none
            }

            state.pendingCursor = cursor
            state.historyEvents.append(.cursorAdvanced(cursor))
            return .none

        case let .failure(error):
            let wasStreaming = state.isHistoryStreaming
            if wasStreaming == false, state.historyError != nil {
                return .none
            }

            state.historyEvents.append(.failure(error))
            state.historyError = error
            state.isHistoryStreaming = false
            state.pendingCursor = nil

            guard let conversationID = state.conversationID, wasStreaming else {
                return .none
            }

            return .merge([
                .cancel(id: CancelID.history(conversationID)),
                .run { send in
                    await send(.historyStreamCompleted)
                }
            ])

        case .completed:
            guard state.isHistoryStreaming else { return .none }

            state.historyEvents.append(.completed)
            state.isHistoryStreaming = false
            return .none

        case .mutation:
            state.historyEvents.append(event)
            return .none

        case .snapshotBatch:
            return .none
        }
    }

    func logIgnoredLiveCursor(
        _ cursor: HistorySyncCursor,
        reason: String,
        state: State
    ) {
        var metadata: Logger.Metadata = [
            "reason": "\(reason)",
            "incoming.lastSyncTimestamp": "\(cursor.lastUpdatedAt.timeIntervalSince1970)",
            "incoming.lastMessageID": "\(cursor.lastMessageID?.uuidString.uppercased() ?? nullIdentifierString)"
        ]

        metadata["confirmed.lastSyncTimestamp"] = "\(state.historyCursor.lastUpdatedAt.timeIntervalSince1970)"
        metadata["confirmed.lastMessageID"] = "\(state.historyCursor.lastMessageID?.uuidString.uppercased() ?? nullIdentifierString)"

        if let pending = state.pendingCursor {
            metadata["pending.lastSyncTimestamp"] = "\(pending.lastUpdatedAt.timeIntervalSince1970)"
            metadata["pending.lastMessageID"] = "\(pending.lastMessageID?.uuidString.uppercased() ?? nullIdentifierString)"
        }

        if let conversationID = state.conversationID {
            metadata["conversationID"] = "\(conversationID.uuidString.lowercased())"
        }

        logger.debug("live_cursor_ignored", metadata: metadata)
    }
}

struct ChatHistoryProjection: Equatable, Sendable {
    private(set) var conversations: [ConversationProjection]
    private(set) var messagesByConversation: [UUID: [MessageProjection]]
    private var messageToConversation: [UUID: UUID]

    init(
        conversations: [ConversationProjection] = [],
        messagesByConversation: [UUID: [MessageProjection]] = [:],
        messageToConversation: [UUID: UUID] = [:]
    ) {
        self.conversations = conversations
        self.messagesByConversation = messagesByConversation
        self.messageToConversation = messageToConversation
    }

    mutating func apply(_ events: [HistorySyncEvent]) {
        for event in events {
            apply(event)
        }
    }

    func messages(for conversationID: UUID) -> [MessageProjection] {
        messagesByConversation[conversationID] ?? []
    }

    private mutating func apply(_ event: HistorySyncEvent) {
        switch event {
        case let .mutation(mutation):
            apply(mutation)

        case .cursorAdvanced, .completed, .failure:
            break

        case .snapshotBatch(let nested):
            for nestedEvent in nested.flatteningSnapshotBatches() {
                apply(nestedEvent)
            }
        }
    }

    private mutating func apply(_ mutation: HistorySyncMutation) {
        switch mutation {
        case let .upsertConversation(snapshot):
            upsertConversation(ConversationProjection(snapshot: snapshot))

        case let .promoteConversation(temp, durable):
            if temp.id != durable.id {
                removeConversation(temp.id)
            }
            upsertConversation(ConversationProjection(snapshot: durable))

        case let .deleteConversation(identifier):
            removeConversation(identifier)

        case let .upsertMessage(snapshot):
            upsertMessage(MessageProjection(snapshot: snapshot))

        case let .promoteMessage(temp, durable):
            if temp.id != durable.id {
                removeMessage(temp.id)
            }
            upsertMessage(MessageProjection(snapshot: durable))

        case let .deleteMessage(identifier):
            removeMessage(identifier)
        }
    }

    private mutating func upsertConversation(_ projection: ConversationProjection) {
        if let index = conversations.firstIndex(where: { $0.id == projection.id }) {
            conversations[index] = projection
        } else {
            conversations.append(projection)
        }

        conversations.sort(by: Self.isConversationBefore)
    }

    private mutating func removeConversation(_ identifier: UUID) {
        if let index = conversations.firstIndex(where: { $0.id == identifier }) {
            conversations.remove(at: index)
        }

        if let messages = messagesByConversation.removeValue(forKey: identifier) {
            for message in messages {
                messageToConversation.removeValue(forKey: message.id)
            }
        }

        let keysToRemove = messageToConversation
            .filter { $0.value == identifier }
            .map(\.key)
        for key in keysToRemove {
            messageToConversation.removeValue(forKey: key)
        }
    }

    private mutating func upsertMessage(_ projection: MessageProjection) {
        if let existingConversation = messageToConversation[projection.id], existingConversation != projection.conversationID {
            removeMessage(projection.id)
        }

        var messages = messagesByConversation[projection.conversationID] ?? []
        if let index = messages.firstIndex(where: { $0.id == projection.id }) {
            messages.remove(at: index)
        }

        messages.append(projection)
        messages.sort(by: Self.isMessageBefore)

        messagesByConversation[projection.conversationID] = messages
        messageToConversation[projection.id] = projection.conversationID
    }

    private mutating func removeMessage(_ identifier: UUID) {
        let conversationID: UUID?
        if let mapped = messageToConversation[identifier] {
            conversationID = mapped
        } else {
            conversationID = messagesByConversation.first { entry in
                entry.value.contains(where: { $0.id == identifier })
            }?.key
        }

        guard let conversationID else {
            return
        }

        var messages = messagesByConversation[conversationID] ?? []
        if let index = messages.firstIndex(where: { $0.id == identifier }) {
            messages.remove(at: index)
        }

        if messages.isEmpty {
            messagesByConversation.removeValue(forKey: conversationID)
        } else {
            messagesByConversation[conversationID] = messages
        }

        messageToConversation.removeValue(forKey: identifier)
    }

    private static func isConversationBefore(
        _ lhs: ConversationProjection,
        _ rhs: ConversationProjection
    ) -> Bool {
        if lhs.lastActivityAt != rhs.lastActivityAt {
            return lhs.lastActivityAt > rhs.lastActivityAt
        }

        return lhs.id.uuidString.lowercased() < rhs.id.uuidString.lowercased()
    }

    private static func isMessageBefore(
        _ lhs: MessageProjection,
        _ rhs: MessageProjection
    ) -> Bool {
        if lhs.createdAt != rhs.createdAt {
            return lhs.createdAt < rhs.createdAt
        }

        if lhs.seq != rhs.seq {
            return lhs.seq < rhs.seq
        }

        return lhs.id.uuidString.lowercased() < rhs.id.uuidString.lowercased()
    }
}

struct ConversationProjection: Equatable, Identifiable, Sendable {
    var id: UUID
    var title: String?
    var createdAt: Date
    var lastActivityAt: Date
    var state: ConversationState
    var isDeleted: Bool

    init(
        id: UUID,
        title: String?,
        createdAt: Date,
        lastActivityAt: Date,
        state: ConversationState,
        isDeleted: Bool
    ) {
        self.id = id
        self.title = title
        self.createdAt = createdAt
        self.lastActivityAt = lastActivityAt
        self.state = state
        self.isDeleted = isDeleted
    }

    init(snapshot: ConversationSnapshot) {
        self.init(
            id: snapshot.id,
            title: snapshot.title,
            createdAt: snapshot.createdAt,
            lastActivityAt: snapshot.lastActivityAt,
            state: snapshot.state,
            isDeleted: snapshot.isDeleted
        )
    }
}

struct MessageProjection: Equatable, Identifiable, Sendable {
    var id: UUID
    var conversationID: UUID
    var seq: Int
    var isDeleted: Bool
    var role: MessageRole
    var text: String
    var createdAt: Date
    var updatedAt: Date

    init(
        id: UUID,
        conversationID: UUID,
        seq: Int,
        isDeleted: Bool,
        role: MessageRole,
        text: String,
        createdAt: Date,
        updatedAt: Date
    ) {
        self.id = id
        self.conversationID = conversationID
        self.seq = seq
        self.isDeleted = isDeleted
        self.role = role
        self.text = text
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    init(snapshot: MessageSnapshot) {
        self.init(
            id: snapshot.id,
            conversationID: snapshot.conversationId,
            seq: snapshot.seq,
            isDeleted: snapshot.isDeleted,
            role: snapshot.role,
            text: snapshot.text,
            createdAt: snapshot.createdAt,
            updatedAt: snapshot.updatedAt
        )
    }
}
