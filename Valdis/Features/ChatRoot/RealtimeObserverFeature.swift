import ComposableArchitecture
import Foundation

@Reducer
struct RealtimeObserverFeature {
    @ObservableState
    struct State: Equatable {
        var isObserving = false
        var isConnected = false
    }

    enum DelegateAction: Equatable {
        case didOpen
        case didClose
        case didReceiveEvent(RealtimeEventEnvelope)
    }

    @CasePathable
    enum Action: Equatable {
        case start
        case stop
        case _event(RealtimeEventEnvelope)
        case _sessionStateChanged(SessionState?)
        case delegate(DelegateAction)
    }

    @Dependency(\.capabilitySessions) private var capabilitySessions

    private enum CancelID: Hashable {
        case sessionStream
        case events
    }

    var body: some ReducerOf<Self> {
        Reduce { state, action in
            switch action {
            case .start:
                guard state.isObserving == false else { return .none }
                state.isObserving = true

                return .merge(
                    observeSessionStateEffect(),
                    currentSessionEffect()
                )

            case .stop:
                guard state.isObserving else { return .none }
                state.isObserving = false
                return .merge(
                    .cancel(id: CancelID.events),
                    .cancel(id: CancelID.sessionStream)
                )

            case let ._event(envelope):
                return .send(.delegate(.didReceiveEvent(envelope)))

            case let ._sessionStateChanged(sessionState):
                let wasConnected = state.isConnected
                let isConnected = sessionState?.isConnected ?? false
                var effects: [Effect<Action>] = []

                if isConnected {
                    if wasConnected == false {
                        effects.append(startEventStreamEffect())
                        effects.append(.send(.delegate(.didOpen)))
                    }
                    state.isConnected = true
                } else {
                    state.isConnected = false
                    effects.append(.cancel(id: CancelID.events))
                    if wasConnected {
                        effects.append(.send(.delegate(.didClose)))
                    }
                }
                return .merge(effects)

            case .delegate:
                return .none
            }
        }
    }

    private func observeSessionStateEffect() -> Effect<Action> {
        .run { send in
            await withTaskCancellationHandler {
                let stream = capabilitySessions.observe(.llm)
                for await state in stream {
                    await send(._sessionStateChanged(state))
                }
            } onCancel: {}
        }
        .cancellable(id: CancelID.sessionStream)
    }

    private func currentSessionEffect() -> Effect<Action> {
        .run { send in
            let state = await capabilitySessions.current(.llm)
            await send(._sessionStateChanged(state))
        }
    }

    private func startEventStreamEffect() -> Effect<Action> {
        return .run { send in
            do {
                try await capabilitySessions.withLlmSession { session, _ in
                    guard let transport = await session.transportConnection() else { return }
                    await withTaskCancellationHandler {
                        let events = transport.events()
                        for await event in events {
                            guard Task.isCancelled == false else { break }
                            if case let .message(envelope) = event {
                                await send(._event(envelope))
                            }
                        }
                    } onCancel: {}
                }
            } catch {}
        }
        .cancellable(id: CancelID.events, cancelInFlight: true)
    }
}
