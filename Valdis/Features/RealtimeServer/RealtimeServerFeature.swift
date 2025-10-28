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

    @Dependency(\.realtimeServerWorkflow)
    private var realtimeServerWorkflow
    @Dependency(\.realtimeServerConnection)
    private var connectionContext
    @Dependency(\.appSettings)
    private var appSettings

    private let log = Logger(label: "RealtimeServerFeature")

    private enum CancelID: Hashable {
        case settings
        case transition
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

                var effects: [Effect<Action>] = [
                    .run { [connectionContext] send in
                        await connectionContext.installRetryAction {
                            await send(.retry)
                        }
                    }
                ]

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
                    .run { [connectionContext] _ in
                        await connectionContext.clearRetryAction()
                    }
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

        let transitionID = UUID()
        state.activeTransition = ActiveTransition(id: transitionID, mode: desiredMode)

        log.info("starting transition to \(desiredMode.logDescription)")

        let serverInstanceId = state.serverInstanceId

        return .run { [realtimeServerWorkflow, connectionContext] send in
            await withTaskCancellationHandler {
                let result = await Self.performTransition(
                    workflow: realtimeServerWorkflow,
                    connection: connectionContext,
                    serverInstanceId: serverInstanceId,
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
        await send(.settingsChanged(initialSnapshot))

        for await state in AsyncPublisher(store.publisher) {
            let snapshot = SettingsSnapshot(settings: state)
            if snapshot != previous {
                previous = snapshot
                await send(.settingsChanged(snapshot))
            }
        }
    }

    static func performTransition(
        workflow: RealtimeServerWorkflowClient,
        connection: RealtimeServerConnectionClient,
        serverInstanceId: UUID,
        desiredMode: ConnectionMode
    ) async -> TransitionResult {
        guard Task.isCancelled == false else { return .cancelled }

        let reconfigureIntent = ServerAppIntent.reconfigure(
            RealtimeServerReconfigureIntent(
                instanceId: serverInstanceId,
                configuration: desiredMode.configuration
            )
        )

        let reconfigureResult = await runServerIntent(
            workflow: workflow,
            connection: connection,
            serverInstanceId: serverInstanceId,
            desiredMode: desiredMode,
            intent: reconfigureIntent
        )

        if case .failed = reconfigureResult {
            return reconfigureResult
        }

        guard Task.isCancelled == false else { return .cancelled }

        switch desiredMode {
        case let .enabled(port):
            let startIntent = ServerAppIntent.startLocal(
                RealtimeServerStartIntent(instanceId: serverInstanceId, port: port)
            )
            return await runServerIntent(
                workflow: workflow,
                connection: connection,
                serverInstanceId: serverInstanceId,
                desiredMode: desiredMode,
                intent: startIntent
            )
        case .disabled:
            let stopIntent = ServerAppIntent.stopLocal(
                RealtimeServerStopIntent(instanceId: serverInstanceId)
            )
            return await runServerIntent(
                workflow: workflow,
                connection: connection,
                serverInstanceId: serverInstanceId,
                desiredMode: desiredMode,
                intent: stopIntent
            )
        }
    }

    static func runServerIntent(
        workflow: RealtimeServerWorkflowClient,
        connection: RealtimeServerConnectionClient,
        serverInstanceId: UUID,
        desiredMode: ConnectionMode,
        intent: ServerAppIntent
    ) async -> TransitionResult {
        guard Task.isCancelled == false else { return .cancelled }

        let stream = await workflow.run(intent)
        var result: TransitionResult = .succeeded

        for await event in stream {
            if Task.isCancelled { return .cancelled }

            if let outcome = await handle(event: event, desiredMode: desiredMode, serverInstanceId: serverInstanceId, connection: connection) {
                switch outcome {
                case .succeeded:
                    result = .succeeded
                    return result
                case let .failed(failure):
                    return .failed(failure)
                case .cancelled:
                    return .cancelled
                }
            }
        }

        return result
    }

    static func handle(
        event: RealtimeServerWorkflowEvent,
        desiredMode: ConnectionMode,
        serverInstanceId: UUID,
        connection: RealtimeServerConnectionClient
    ) async -> TransitionResult? {
        guard case let .status(instanceId, status) = event, instanceId == serverInstanceId else {
            return nil
        }
        return await handle(status: status, desiredMode: desiredMode, connection: connection)
    }

    static func handle(
        status: RealtimeServerWorkflowStatus,
        desiredMode: ConnectionMode,
        connection: RealtimeServerConnectionClient
    ) async -> TransitionResult? {
        switch status {
        case .idle:
            await connection.setIdle()
            if desiredMode == .disabled {
                return .succeeded
            }
            return nil
        case let .starting(port):
            await connection.setConnecting(attemptedPort: port)
            return nil
        case let .running(port):
            await connection.setConnected(port: port)
            return .succeeded
        case let .stopping(currentPort):
            await connection.setDisconnecting(currentPort: currentPort)
            return nil
        case let .failed(failure):
            let (failureValue, error) = makeError(from: failure)
            await connection.setError(error, failure.attemptedPort)
            return .failed(failureValue)
        }
    }

    static func makeError(
        from failure: RealtimeServerWorkflowFailure
    ) -> (TransitionFailure, NSError) {
        var userInfo: [String: Any] = [NSLocalizedDescriptionKey: failure.message]
        if let detail = failure.detail, detail.isEmpty == false {
            userInfo[NSLocalizedFailureReasonErrorKey] = detail
        }
        let domain = failure.domain ?? "RealtimeServer"
        let code = failure.code ?? -1
        let error = NSError(domain: domain, code: code, userInfo: userInfo)
        let failureValue = TransitionFailure(
            domain: domain,
            code: code,
            message: failure.message,
            detail: failure.detail
        )
        return (failureValue, error)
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
