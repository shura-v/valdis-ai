import Combine
import ComposableArchitecture
import Foundation
import Logging

@Reducer
struct RealtimeServerFeature {
    @ObservableState
    struct State: Equatable {
        var subscriberCount: Int
        var pendingSnapshot: SettingsSnapshot?
        var lastSnapshot: SettingsSnapshot?
        var lastHandledTaskNonce: Int?
        var isExecuting: Bool
        var taskNonce: Int
        var activeTransition: ActiveTransition?
        var lastCompletedTransitionID: UUID?
        let serverInstanceId: UUID

        init(serverInstanceId: UUID = UUID()) {
            self.subscriberCount = 0
            self.pendingSnapshot = nil
            self.lastSnapshot = nil
            self.lastHandledTaskNonce = nil
            self.isExecuting = false
            self.taskNonce = 0
            self.activeTransition = nil
            self.lastCompletedTransitionID = nil
            self.serverInstanceId = serverInstanceId
        }
    }

    @CasePathable
    enum Action: Equatable {
        case task
        case onAppear
        case onDisappear
        case retry
        case settingsChanged(SettingsSnapshot)
        case transitionFinished(id: UUID, mode: ConnectionMode, result: TransitionResult)
    }

    @Dependency(\.realtimeServerClient)
    private var realtimeServerClient
    @Dependency(\.realtimeServerConnection)
    private var connectionContext
    @Dependency(\.appSettings)
    private var appSettings
    @Dependency(\.uuid)
    private var uuid: IdGenerator

    private let log = Logger(label: "RealtimeServerFeature")

    private enum CancelID: Hashable {
        case settings
        case transition
        case retryHandler
    }

    var body: some ReducerOf<Self> {
        Reduce { state, action in
            switch action {
            case .task:
                return observeSettings()

            case .onAppear:
                state.subscriberCount &+= 1

                guard state.subscriberCount == 1 else {
                    return .none
                }

                let retryEffect: Effect<Action> = .run { [connectionContext] send in
                    try await withTaskCancellationHandler {
                        await connectionContext.installRetryAction {
                            await send(.retry)
                        }
                        try await Task.never()
                    } onCancel: {
                        Task { await connectionContext.clearRetryAction() }
                    }
                }
                .cancellable(id: CancelID.retryHandler)

                var effects: [Effect<Action>] = [retryEffect]

                if let snapshot = state.lastSnapshot {
                    state.pendingSnapshot = snapshot
                    effects.append(startPendingTransition(state: &state))
                }

                return .merge(effects)

            case .onDisappear:
                if state.subscriberCount > 0 {
                    state.subscriberCount -= 1
                }

                guard state.subscriberCount == 0 else {
                    return .none
                }

                state.lastHandledTaskNonce = nil

                return .merge(
                    .cancel(id: CancelID.transition),
                    .cancel(id: CancelID.retryHandler)
                )

            case .retry:
                state.taskNonce &+= 1

                guard let snapshot = state.lastSnapshot else {
                    return .none
                }

                state.pendingSnapshot = snapshot

                return scheduleConnect(state: &state, cancelActive: state.isExecuting)

            case let .settingsChanged(snapshot):
                if state.subscriberCount == 0 {
                    state.lastSnapshot = snapshot
                    state.lastHandledTaskNonce = nil
                    return .none
                }

                let currentNonce = state.taskNonce
                let hasPendingWork = state.pendingSnapshot != nil || state.isExecuting
                let isDuplicateSnapshot = state.lastSnapshot == snapshot
                let isDuplicateNonce = state.lastHandledTaskNonce == currentNonce

                guard hasPendingWork || !isDuplicateSnapshot || !isDuplicateNonce else {
                    return .none
                }

                state.pendingSnapshot = snapshot

                return scheduleConnect(state: &state, cancelActive: state.isExecuting)

            case let .transitionFinished(id, mode, result):
                if state.lastCompletedTransitionID == id {
                    return startPendingTransition(state: &state)
                }

                let isActiveTransition = state.activeTransition?.id == id
                let hasSupersedingTransition = state.activeTransition != nil && !isActiveTransition

                if hasSupersedingTransition {
                    log.info("ignoring completion for superseded transition \(mode.logDescription)")
                    state.lastCompletedTransitionID = id
                    return .none
                }

                if isActiveTransition {
                    state.activeTransition = nil
                }

                state.isExecuting = false

                switch result {
                case .succeeded:
                    log.info("transition to \(mode.logDescription) completed successfully")
                case .cancelled:
                    log.info("transition to \(mode.logDescription) ended due to cancellation")
                case let .failed(failure):
                    log.error("transition to \(mode.logDescription) ended with error: \(failure.logDescription)")
                }

                state.lastCompletedTransitionID = id
                state.lastHandledTaskNonce = state.taskNonce

                return startPendingTransition(state: &state)
            }
        }
    }
}

private extension RealtimeServerFeature {
    func observeSettings() -> Effect<Action> {
        .run { [appSettings] send in
            let store = await appSettings()
            await Self.observeSettings(store: store, send: send)
        }
        .cancellable(id: CancelID.settings, cancelInFlight: true)
    }

    func scheduleConnect(state: inout State, cancelActive: Bool) -> Effect<Action> {
        var effects: [Effect<Action>] = []

        if cancelActive {
            if let active = state.activeTransition {
                log.info(
                    "cancelling transition to \(active.mode.logDescription) in favour of next request"
                )
            }
            effects.append(.cancel(id: CancelID.transition))
        }

        effects.append(startPendingTransition(state: &state))

        return .merge(effects)
    }

    func startPendingTransition(state: inout State) -> Effect<Action> {
        guard state.subscriberCount > 0 else { return .none }
        guard state.isExecuting == false else { return .none }
        guard let snapshot = state.pendingSnapshot else { return .none }

        state.pendingSnapshot = nil
        state.isExecuting = true
        state.lastSnapshot = snapshot

        let desiredMode = snapshot.makeDesiredMode()
        log.info("connectIfNeeded invoked -> desired \(desiredMode.logDescription)")

        let transitionID = uuid.next()
        state.activeTransition = ActiveTransition(id: transitionID, mode: desiredMode)

        log.info("starting transition to \(desiredMode.logDescription)")

        return .run { [realtimeServerClient, connectionContext] send in
            await withTaskCancellationHandler {
                let result = await Self.performTransition(
                    client: realtimeServerClient,
                    connection: connectionContext,
                    desiredMode: desiredMode
                )
                await send(.transitionFinished(id: transitionID, mode: desiredMode, result: result))
            } onCancel: {
                Task<Void, Never> {
                    await send(.transitionFinished(id: transitionID, mode: desiredMode, result: .cancelled))
                }
            }
        }
        .cancellable(id: CancelID.transition, cancelInFlight: true)
    }
}

private extension RealtimeServerFeature {
    @MainActor
    static func observeSettings(
        store: StoreOf<AppSettingsFeature>,
        send: Send<Action>
    ) async {
        var previous: SettingsSnapshot?
        let initialSnapshot = SettingsSnapshot(settings: store.state)
        previous = initialSnapshot
        send(.settingsChanged(initialSnapshot))

        for await state in AsyncPublisher(store.publisher) {
            let snapshot = SettingsSnapshot(settings: state)
            if snapshot != previous {
                previous = snapshot
                send(.settingsChanged(snapshot))
            }
        }
    }

    static func performTransition(
        client: RealtimeServerClient,
        connection: RealtimeServerConnectionClient,
        desiredMode: ConnectionMode
    ) async -> TransitionResult {
        guard Task.isCancelled == false else { return .cancelled }

        let configureEvent = await client.configure(desiredMode.configuration)

        if Task.isCancelled { return .cancelled }

        if let result = await evaluate(
            event: configureEvent,
            desiredMode: desiredMode,
            connection: connection
        ) {
            switch result {
            case .succeeded:
                if desiredMode == .disabled {
                    return .succeeded
                }
            case .failed, .cancelled:
                return result
            }
        }

        guard Task.isCancelled == false else { return .cancelled }

        switch desiredMode {
        case let .enabled(port):
            await connection.setConnecting(port)
            let startEvent = await client.start(port)
            if Task.isCancelled { return .cancelled }
            return await resolve(
                event: startEvent,
                desiredMode: desiredMode,
                connection: connection
            )

        case .disabled:
            await connection.setDisconnecting(nil)
            let stopEvent = await client.stop()
            if Task.isCancelled { return .cancelled }
            return await resolve(
                event: stopEvent,
                desiredMode: desiredMode,
                connection: connection
            )
        }
    }

    static func evaluate(
        event: RealtimeServerEvent,
        desiredMode: ConnectionMode,
        connection: RealtimeServerConnectionClient
    ) async -> TransitionResult? {
        switch event {
        case .configured:
            return nil
        case let .started(endpoint):
            await connection.setConnected(endpoint.port)
            return .succeeded
        case .stopped:
            await connection.setIdle()
            switch desiredMode {
            case .enabled:
                return .cancelled
            case .disabled:
                return .succeeded
            }
        case let .failed(error):
            let (failureValue, nsError) = makeError(from: error)
            await connection.setError(nsError, error.attemptedPort)
            return .failed(failureValue)
        }
    }

    static func resolve(
        event: RealtimeServerEvent,
        desiredMode: ConnectionMode,
        connection: RealtimeServerConnectionClient
    ) async -> TransitionResult {
        if let outcome = await evaluate(
            event: event,
            desiredMode: desiredMode,
            connection: connection
        ) {
            return outcome
        }
        return .succeeded
    }

    static func makeError(
        from error: RealtimeServerError
    ) -> (TransitionFailure, NSError) {
        var userInfo: [String: Any] = [NSLocalizedDescriptionKey: error.message]
        if let detail = error.detail, detail.isEmpty == false {
            userInfo[NSLocalizedFailureReasonErrorKey] = detail
        }
        let domain = error.domain ?? "RealtimeServer"
        let code = error.code ?? -1
        let nsError = NSError(domain: domain, code: code, userInfo: userInfo)
        let failureValue = TransitionFailure(
            domain: domain,
            code: code,
            message: error.message,
            detail: error.detail
        )
        return (failureValue, nsError)
    }
}

extension RealtimeServerFeature {
    struct SettingsSnapshot: Equatable, Sendable {
        let isLocalServerEnabled: Bool
        let localPort: Int

        init(settings: AppSettingsFeature.State) {
            self.isLocalServerEnabled = settings.isLocalRealtimeServerEnabled
            self.localPort = settings.realtimeLocalServerPort
        }

        func makeDesiredMode() -> ConnectionMode {
            if isLocalServerEnabled {
                return .enabled(port: localPort)
            }
            return .disabled
        }
    }

    enum ConnectionMode: Equatable, Sendable {
        case enabled(port: Int)
        case disabled

        var logDescription: String {
            switch self {
            case let .enabled(port):
                return "enabled(port: \(port))"
            case .disabled:
                return "disabled"
            }
        }

        var configuration: RealtimeServerConfiguration {
            switch self {
            case let .enabled(port):
                return .local(port: port)
            case .disabled:
                return .disabled
            }
        }
    }

    enum TransitionResult: Equatable, Sendable {
        case succeeded
        case failed(TransitionFailure)
        case cancelled
    }

    struct TransitionFailure: Equatable, Sendable {
        let domain: String
        let code: Int
        let message: String
        let detail: String?

        var logDescription: String {
            if let detail, detail.isEmpty == false {
                return "\(domain)#\(code): \(message) – \(detail)"
            }
            return "\(domain)#\(code): \(message)"
        }
    }

    struct ActiveTransition: Equatable, Sendable {
        let id: UUID
        let mode: ConnectionMode
    }
}
