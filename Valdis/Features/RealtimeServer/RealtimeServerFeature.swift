import Combine
import ComposableArchitecture
import Foundation
import Logging

enum RealtimeServerPassword {
    static let keychainRef: String = "kc.realtime.server.password"
    static let byteLength: Int = 24
}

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
        var connectionView: ConnectionViewState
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
            self.connectionView = ConnectionViewState()
            self.serverInstanceId = serverInstanceId
        }
    }

    @CasePathable
    enum Action: Equatable {
        case task
        case onAppear
        case onDisappear
        case retry
        case connectionStatusChanged(ConnectionStatusEvent)
        case settingsChanged(SettingsSnapshot)
        case transitionFinished(id: UUID, mode: ConnectionMode, result: TransitionResult)
    }

    @Dependency(\.realtimeServerClient)
    private var realtimeServerClient
    @Dependency(\.appSettings)
    private var appSettings
    @Dependency(\.appSettingsClient)
    private var appSettingsClient
    @Dependency(\.uuid)
    private var uuid: IdGenerator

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
                if let snapshot = state.lastSnapshot {
                    state.pendingSnapshot = snapshot
                    return startPendingTransition(state: &state)
                }
                return .none

            case .onDisappear:
                if state.subscriberCount > 0 {
                    state.subscriberCount -= 1
                }

                guard state.subscriberCount == 0 else {
                    return .none
                }

                state.lastHandledTaskNonce = nil

                return .cancel(id: CancelID.transition)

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

            let desiredMode = snapshot.makeDesiredMode()
            let pendingMode = state.pendingSnapshot?.makeDesiredMode()

            if pendingMode == desiredMode {
                return .none
            }

            if let activeMode = state.activeTransition?.mode,
                activeMode == desiredMode,
                pendingMode == nil
            {
                return .none
            }

            let currentNonce = state.taskNonce
            let isDuplicateSnapshot = state.lastSnapshot == snapshot
            let isDuplicateNonce = state.lastHandledTaskNonce == currentNonce

            guard state.pendingSnapshot != nil || !isDuplicateSnapshot || !isDuplicateNonce else {
                return .none
            }

            state.pendingSnapshot = snapshot

            let shouldCancelActive = state.isExecuting && state.activeTransition?.mode != desiredMode

            return scheduleConnect(state: &state, cancelActive: shouldCancelActive)

        case let .connectionStatusChanged(event):
            var sideEffects: [Effect<Action>] = []
            let desiredMode = state.pendingSnapshot?.makeDesiredMode()
                ?? state.lastSnapshot?.makeDesiredMode()
            let isDisabling = desiredMode == .disabled
            let isConflict = state.connectionView.lastFailure?.domain == "RealtimeServerConfiguration"
            if isConflict && isDisabling == false {
                switch event {
                case .failed, .connecting, .connected:
                    break
                case .idle, .disconnecting:
                    return .none
                }
            }

            switch event {
            case .idle:
                state.connectionView.status = .idle
                state.connectionView.lastAttemptPort = nil
                if isDisabling {
                    state.connectionView.lastFailure = nil
                }

            case let .connecting(port):
                state.connectionView.status = .connecting
                state.connectionView.lastAttemptPort = port
                state.connectionView.lastFailure = nil

            case let .disconnecting(port):
                state.connectionView.status = .disconnecting
                state.connectionView.lastAttemptPort = port
                if isDisabling {
                    state.connectionView.lastFailure = nil
                }

            case let .connected(port):
                state.connectionView.status = .connected
                state.connectionView.lastAttemptPort = port
                state.connectionView.lastFailure = nil

            case let .failed(failure, port):
                state.connectionView.status = .error
                state.connectionView.lastAttemptPort = port
                state.connectionView.lastFailure = failure
                if failure.domain == "RealtimeServerConfiguration" {
                    sideEffects.append(
                        .run { [appSettingsClient] _ in
                            await appSettingsClient.setLocalRealtimeServerEnabled(false)
                        }
                    )
                }
            }
            return .merge(sideEffects)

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

        return .run { [realtimeServerClient, appSettingsClient] send in
            await withTaskCancellationHandler {
                let result = await Self.performTransition(
                    client: realtimeServerClient,
                    desiredMode: desiredMode,
                    send: send,
                    appSettingsClient: appSettingsClient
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
        desiredMode: ConnectionMode,
        send: Send<Action>,
        appSettingsClient: AppSettingsClient
    ) async -> TransitionResult {
        guard Task.isCancelled == false else { return .cancelled }

        let configureEvent = await client.configure(desiredMode.configuration)

        if Task.isCancelled { return .cancelled }

        if let result = await evaluate(
            event: configureEvent,
            desiredMode: desiredMode,
            send: send,
            appSettingsClient: appSettingsClient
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
            await send(.connectionStatusChanged(.connecting(port)))
            let startEvent = await client.start(port)
            if Task.isCancelled { return .cancelled }
            return await resolve(
                event: startEvent,
                desiredMode: desiredMode,
                send: send,
                appSettingsClient: appSettingsClient
            )

        case .disabled:
            await send(.connectionStatusChanged(.disconnecting(nil)))
            let stopEvent = await client.stop()
            if Task.isCancelled { return .cancelled }
            return await resolve(
                event: stopEvent,
                desiredMode: desiredMode,
                send: send,
                appSettingsClient: appSettingsClient
            )
        }
    }

    static func evaluate(
        event: RealtimeServerEvent,
        desiredMode: ConnectionMode,
        send: Send<Action>,
        appSettingsClient: AppSettingsClient
    ) async -> TransitionResult? {
        switch event {
        case .configured:
            return nil
        case let .started(endpoint):
            await send(.connectionStatusChanged(.connected(endpoint.port)))
            return .succeeded
        case .stopped:
            await send(.connectionStatusChanged(.idle))
            switch desiredMode {
            case .enabled:
                return .cancelled
            case .disabled:
                return .succeeded
            }
        case let .failed(error):
            let failureValue = makeError(from: error)
            await send(.connectionStatusChanged(.failed(failureValue, error.attemptedPort)))
            await runFailureSideEffects(failure: failureValue, appSettingsClient: appSettingsClient)
            return .failed(failureValue)
        }
    }

    static func resolve(
        event: RealtimeServerEvent,
        desiredMode: ConnectionMode,
        send: Send<Action>,
        appSettingsClient: AppSettingsClient
    ) async -> TransitionResult {
        if let outcome = await evaluate(
            event: event,
            desiredMode: desiredMode,
            send: send,
            appSettingsClient: appSettingsClient
        ) {
            return outcome
        }
        return .succeeded
    }

    static func makeError(
        from error: RealtimeServerError
    ) -> TransitionFailure {
        let domain = error.domain ?? "RealtimeServer"
        let code = error.code ?? -1
        return TransitionFailure(
            domain: domain,
            code: code,
            message: error.message,
            detail: error.detail
        )
    }
}

private extension RealtimeServerFeature {
    static func runFailureSideEffects(
        failure: TransitionFailure,
        appSettingsClient: AppSettingsClient
    ) async {
        if failure.domain == "RealtimeServerConfiguration" {
            await appSettingsClient.setLocalRealtimeServerEnabled(false)
        }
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

    struct ConnectionViewState: Equatable, Sendable {
        enum Status: Equatable, Sendable {
            case idle
            case connecting
            case disconnecting
            case connected
            case error
        }

        var status: Status = .idle
        var lastFailure: TransitionFailure?
        var lastAttemptPort: Int?
    }

    enum ConnectionStatusEvent: Equatable, Sendable {
        case idle
        case connecting(Int?)
        case disconnecting(Int?)
        case connected(Int?)
        case failed(TransitionFailure, Int?)
    }
}
