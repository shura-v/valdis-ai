import ComposableArchitecture
import Foundation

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

        init(
            conversationID: UUID? = nil,
            historyCursor: HistorySyncCursor = HistorySyncCursor(),
            historyEvents: [HistorySyncEvent] = [],
            historyError: HistorySyncError? = nil,
            isHistoryAttached: Bool = false,
            isHistoryStreaming: Bool = false
        ) {
            self.conversationID = conversationID
            self.historyCursor = historyCursor
            self.historyEvents = historyEvents
            self.historyError = historyError
            self.isHistoryAttached = isHistoryAttached
            self.isHistoryStreaming = isHistoryStreaming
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

    private enum CancelID: Hashable {
        case history(UUID)
        case historyPersistence(UUID)
    }

    var body: some ReducerOf<Self> {
        Reduce { state, action in
            switch action {
            case let .attach(conversationID, descriptor):
                var effects: [Effect<Action>] = []

                if let previous = state.conversationID {
                    effects.append(.cancel(id: CancelID.history(previous)))
                    effects.append(.cancel(id: CancelID.historyPersistence(previous)))
                }

                state.conversationID = conversationID
                state.historyCursor = HistorySyncCursor()
                state.historyEvents.removeAll()
                state.historyError = nil
                state.isHistoryAttached = true
                state.isHistoryStreaming = true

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
                    return processHistoryEvents(orderedEvents, state: &state)

                case let .failure(error):
                    state.isHistoryStreaming = false
                    state.historyError = HistorySyncError(message: String(describing: error))
                    if let conversationID = state.conversationID {
                        return .cancel(id: CancelID.history(conversationID))
                    }
                    return .none
                }

            case let .historyEvent(event):
                return processHistoryEvents([event], state: &state)

            case .historyStreamCompleted:
                state.isHistoryStreaming = false
                return .none
            }
        }
    }
}

private extension ChatShellPrototype {
    func processHistoryEvents(
        _ events: [HistorySyncEvent],
        state: inout State
    ) -> Effect<Action> {
        guard events.isEmpty == false else { return .none }

        var filteredEvents: [HistorySyncEvent] = []
        var greatestCursor = state.historyCursor

        for event in events {
            switch event {
            case let .cursorAdvanced(cursor):
                if greatestCursor.isLexicographicallyBefore(cursor) {
                    greatestCursor = cursor
                    filteredEvents.append(.cursorAdvanced(cursor))
                }
            default:
                filteredEvents.append(event)
            }
        }

        guard filteredEvents.isEmpty == false else { return .none }

        state.historyEvents.append(contentsOf: filteredEvents)

        let historySyncStateClient = historySyncStateClient
        let conversationID = state.conversationID
        var effects: [Effect<Action>] = []

        var lastCursor: HistorySyncCursor?

        for event in filteredEvents {
            switch event {
            case let .cursorAdvanced(cursor):
                state.historyCursor = cursor
                lastCursor = cursor

            case let .failure(error):
                state.historyError = error
                state.isHistoryStreaming = false
                if let conversationID {
                    effects.append(.cancel(id: CancelID.history(conversationID)))
                }

            case .completed:
                state.isHistoryStreaming = false

            case .mutation:
                break
            }
        }

        if
            let conversationID,
            let cursor = lastCursor
        {
            effects.append(
                .run { _ in
                    try await historySyncStateClient.saveCursor(cursor, for: conversationID)
                }
                .cancellable(id: CancelID.historyPersistence(conversationID))
            )
        }

        if effects.isEmpty {
            return .none
        }

        return .merge(effects)
    }
}
