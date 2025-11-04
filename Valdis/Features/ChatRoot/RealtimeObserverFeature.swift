import ComposableArchitecture

@Reducer
struct RealtimeObserverFeature {
    @ObservableState
    struct State: Equatable {
        var isObserving = false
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
        case _opened
        case _closed
        case _event(RealtimeEventEnvelope)
        case delegate(DelegateAction)
    }

    @Dependency(\.chatRealtime) private var chatRealtime

    private enum CancelID: Hashable {
        case opened
        case closed
        case events
        case connectionProbe
    }

    var body: some ReducerOf<Self> {
        Reduce { state, action in
            switch action {
            case .start:
                guard state.isObserving == false else { return .none }
                state.isObserving = true

                let observeOpened: Effect<Action> = .run { send in
                    await withTaskCancellationHandler {
                        let opened = await MainActor.run { chatRealtime.opened() }
                        for await _ in opened {
                            await send(._opened)
                        }
                    } onCancel: {}
                }
                .cancellable(id: CancelID.opened)

                let observeClosed: Effect<Action> = .run { send in
                    await withTaskCancellationHandler {
                        let closed = await MainActor.run { chatRealtime.closed() }
                        for await _ in closed {
                            await send(._closed)
                        }
                    } onCancel: {}
                }
                .cancellable(id: CancelID.closed)

                let observeEvents: Effect<Action> = .run { send in
                    await withTaskCancellationHandler {
                        let events = await MainActor.run { chatRealtime.events() }
                        for await event in events {
                            guard let envelope = try? RealtimeEventEnvelope(event) else { continue }
                            await send(._event(envelope))
                        }
                    } onCancel: {}
                }
                .cancellable(id: CancelID.events)

                let probeConnection: Effect<Action> = .run { send in
                    let isConnected = await MainActor.run {
                        chatRealtime.connectionState() == .connected
                    }
                    if isConnected {
                        await send(._opened)
                    }
                }
                .cancellable(id: CancelID.connectionProbe, cancelInFlight: true)

                return .merge(
                    observeOpened,
                    observeClosed,
                    observeEvents,
                    probeConnection
                )

            case .stop:
                guard state.isObserving else { return .none }
                state.isObserving = false
                return .merge(
                    .cancel(id: CancelID.opened),
                    .cancel(id: CancelID.closed),
                    .cancel(id: CancelID.events),
                    .cancel(id: CancelID.connectionProbe)
                )

            case ._opened:
                return .send(.delegate(.didOpen))

            case ._closed:
                return .send(.delegate(.didClose))

            case let ._event(envelope):
                return .send(.delegate(.didReceiveEvent(envelope)))

            case .delegate:
                return .none
            }
        }
    }
}
