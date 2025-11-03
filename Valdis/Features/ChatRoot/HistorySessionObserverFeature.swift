import ComposableArchitecture
import Foundation
import Logging

@Reducer
struct HistorySessionObserverFeature {
    @ObservableState
    struct State: Equatable {
        var binding = HistorySessionBinding()
        var isObserving = false
    }

    struct HistorySessionBinding: Equatable {
        var state: SessionState?
        var providerId: UUID?
        var connectionId: UUID?
        var phase: SessionPhase = .idle
        var hook: DisconnectHookToken?

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.state == rhs.state &&
                lhs.providerId == rhs.providerId &&
                lhs.connectionId == rhs.connectionId &&
                lhs.phase == rhs.phase &&
                lhs.hook == rhs.hook
        }
    }

    enum DelegateAction: Equatable {
        case syncRequested(resetState: Bool)
    }

    @CasePathable
    enum Action: Equatable {
        case start
        case stop
        case _sessionStateChanged(SessionState)
        case _beforeDisconnect(SessionDisconnectReason)
        case _hookUpdated(DisconnectHookToken?)
        case _requestSync(resetState: Bool)
        case delegate(DelegateAction)
    }

    @Dependency(\.capabilitySessions) private var capabilitySessions
    @Dependency(\.historySyncStateClient) private var historySyncStateClient: any HistorySyncStateClientType
    @Dependency(\.appSettings) private var appSettings

    private let logger = Logger(label: "ChatRoot.HistoryObserver")

    private enum CancelID: Hashable {
        case observation
        case sync
    }

    var body: some ReducerOf<Self> {
        Reduce { state, action in
            switch action {
            case .start:
                guard state.isObserving == false else { return .none }
                state.isObserving = true

                return .run { [capabilitySessions] send in
                    await withTaskCancellationHandler {
                        let stream = capabilitySessions.observe(.history)
                        for await sessionState in stream {
                            await send(._sessionStateChanged(sessionState))
                        }
                    } onCancel: {}
                }
                .cancellable(id: CancelID.observation)

            case .stop:
                guard state.isObserving else { return .none }
                state.isObserving = false

                var effects: [Effect<Action>] = [
                    .cancel(id: CancelID.observation),
                    .cancel(id: CancelID.sync)
                ]

                if let token = state.binding.hook {
                    let tokenToRemove = token
                    effects.append(
                        .run { [capabilitySessions] _ in
                            await capabilitySessions.removeBeforeDisconnectHook(tokenToRemove)
                        }
                    )
                }

                state.binding = HistorySessionBinding()
                return .merge(effects)

            case let ._sessionStateChanged(sessionState):
                var binding = state.binding
                let previousProviderId = binding.providerId
                let previousPhase = binding.phase
                let previousHook = binding.hook

                binding.state = sessionState
                let newProviderId = sessionState.provider?.id
                let newConnectionId = sessionState.connectionId
                let newPhase = sessionState.phase
                let hasActiveSession = sessionState.provider != nil

                var effects: [Effect<Action>] = []

                if let hook = previousHook,
                   hook.connectionId != newConnectionId || hasActiveSession == false {
                    let tokenToRemove = hook
                    effects.append(
                        .run { [capabilitySessions] _ in
                            await capabilitySessions.removeBeforeDisconnectHook(tokenToRemove)
                        }
                    )
                    binding.hook = nil
                }

                if hasActiveSession,
                   let newConnectionId,
                   binding.hook?.connectionId != newConnectionId {
                    effects.append(
                        .run { [capabilitySessions] send in
                            guard let token = await capabilitySessions.addBeforeDisconnectHook(.history, {
                                guard let reason = CapabilitySessionDisconnectContext.current?.reason else { return }
                                await send(._beforeDisconnect(reason))
                            }) else { return }
                            await send(._hookUpdated(token))
                        }
                    )
                }

                binding.providerId = newProviderId
                binding.connectionId = newConnectionId
                binding.phase = newPhase

                state.binding = binding

                if hasActiveSession {
                    let providerChanged = newProviderId != previousProviderId
                    if providerChanged, let _ = newProviderId {
                        effects.append(.send(._requestSync(resetState: true)))
                    } else if newPhase == .connected,
                              previousPhase != .connected,
                              newProviderId == previousProviderId,
                              newProviderId != nil {
                        effects.append(.send(._requestSync(resetState: false)))
                    }
                }

                return .merge(effects)

            case let ._beforeDisconnect(reason):
                guard reason == .selectionChanged || reason == .explicitReset else {
                    return .none
                }
                guard state.binding.state?.provider != nil else {
                    return .none
                }
                return .send(._requestSync(resetState: true))

            case let ._hookUpdated(token):
                state.binding.hook = token
                return .none

            case let ._requestSync(resetState):
                guard state.binding.state?.provider != nil else {
                    return .none
                }

                return .run { [historySyncStateClient, appSettings, logger] send in
                    let isLocalServerEnabled = await MainActor.run {
                        appSettings().withState(\.isLocalRealtimeServerEnabled)
                    }

                    guard isLocalServerEnabled == false else { return }

                    if resetState {
                        do {
                            try await historySyncStateClient.resetState()
                        } catch {
                            logger.error(
                                "Failed to reset history sync state",
                                metadata: ["error": .string(String(describing: error))]
                            )
                        }
                    }

                    await send(.delegate(.syncRequested(resetState: resetState)))
                }
                .cancellable(id: CancelID.sync, cancelInFlight: true)

            case .delegate:
                return .none
            }
        }
    }
}
