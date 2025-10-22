import ComposableArchitecture

@Reducer
struct ChatRootFeature {
    @ObservableState
    struct State: Equatable {
        var list = ChatListFeature.State()
        var conversation = ChatConversationFeature.State()
        var isObservingRealtime = false

        init(
            list: ChatListFeature.State = .init(),
            conversation: ChatConversationFeature.State = .init(),
            isObservingRealtime: Bool = false
        ) {
            self.list = list
            self.conversation = conversation
            self.isObservingRealtime = isObservingRealtime
        }
    }

    @CasePathable
    enum Action: Equatable {
        case onAppear
        case onDisappear
        case realtimeOpened
        case realtimeClosed
        case realtimeEvent(RealtimeEventEnvelope)
        case list(ChatListFeature.Action)
        case conversation(ChatConversationFeature.Action)
    }

    @Dependency(\.chatRealtime) var chatRealtime

    private enum CancelID: Hashable {
        case realtimeOpened
        case realtimeClosed
        case realtimeEvents
        case connectionProbe
    }

    var body: some ReducerOf<Self> {
        Reduce { state, action in
            switch action {
            case .onAppear:
                var effects: [Effect<Action>] = [
                    .send(.list(.onAppear))
                ]

                if state.isObservingRealtime == false {
                    state.isObservingRealtime = true

                    effects.append(
                        .run { send in
                            await withTaskCancellationHandler {
                                let opened = await MainActor.run { chatRealtime.opened() }
                                for await _ in opened {
                                    await send(.realtimeOpened)
                                }
                            } onCancel: {}
                        }
                        .cancellable(id: CancelID.realtimeOpened)
                    )

                    effects.append(
                        .run { send in
                            await withTaskCancellationHandler {
                                let closed = await MainActor.run { chatRealtime.closed() }
                                for await _ in closed {
                                    await send(.realtimeClosed)
                                }
                            } onCancel: {}
                        }
                        .cancellable(id: CancelID.realtimeClosed)
                    )

                    effects.append(
                        .run { send in
                            await withTaskCancellationHandler {
                                let events = await MainActor.run { chatRealtime.events() }
                                for await event in events {
                                    guard let envelope = try? RealtimeEventEnvelope(event) else { continue }
                                    await send(.realtimeEvent(envelope))
                                }
                            } onCancel: {}
                        }
                        .cancellable(id: CancelID.realtimeEvents)
                    )

                    effects.append(
                        .run { send in
                            let isConnected = await MainActor.run {
                                chatRealtime.connectionState() == .connected
                            }
                            if isConnected {
                                await send(.realtimeOpened)
                            }
                        }
                        .cancellable(id: CancelID.connectionProbe, cancelInFlight: true)
                    )
                }

                return .merge(effects)

            case .onDisappear:
                guard state.isObservingRealtime else {
                    return .none
                }
                state.isObservingRealtime = false
                return .merge([
                    .cancel(id: CancelID.realtimeOpened),
                    .cancel(id: CancelID.realtimeClosed),
                    .cancel(id: CancelID.realtimeEvents),
                    .cancel(id: CancelID.connectionProbe)
                ])

            case .realtimeOpened:
                return .merge([
                    .send(.list(.agent(.didOpen))),
                    .send(.conversation(.agent(.didOpen)))
                ])

            case .realtimeClosed:
                return .merge([
                    .send(.list(.agent(.didClose))),
                    .send(.conversation(.agent(.didClose)))
                ])

            case let .realtimeEvent(event):
                return .send(.conversation(.realtimeEvent(event)))

            case let .conversation(.delegate(delegateAction)):
                switch delegateAction {
                case .requestPrimarySync:
                    return .send(.list(.load))

                case let .conversationEvent(event):
                    return .send(.list(.conversationEvent(event)))

                case let .listResponse(response):
                    return .send(.list(.listResponse(response)))

                case let .listError(error):
                    return .send(.list(.listError(error)))
                }

            case .list, .conversation:
                return .none
            }
        }

        Scope(state: \.list, action: \.list) {
            ChatListFeature()
        }
        Scope(state: \.conversation, action: \.conversation) {
            ChatConversationFeature()
        }
    }
}
