import Dependencies
import Foundation
import Logging

enum HistoryPipelineEvent: Equatable, Sendable {
    case syncRequested(resetState: Bool)
}

struct HistoryPipelineClient: Sendable {
    var events: @Sendable () -> AsyncStream<HistoryPipelineEvent>
}

extension HistoryPipelineClient {
    static let unimplemented = Self(
        events: {
            AsyncStream { continuation in
                continuation.finish()
            }
        }
    )

    static func live(
        logger: Logger = Logger(label: "HistoryPipeline")
    ) -> Self {
        let dependencies = LiveDependencies()
        let actor = HistoryPipelineActor(
            logger: logger,
            capabilitySessions: dependencies.capabilitySessions,
            historySyncState: dependencies.historySyncStateClient,
            appSettings: dependencies.appSettings
        )
        return Self(
            events: {
                AsyncStream { continuation in
                    let streamTask = Task {
                        let stream = await actor.events()
                        for await event in stream {
                            guard Task.isCancelled == false else { break }
                            continuation.yield(event)
                        }
                        continuation.finish()
                    }
                    continuation.onTermination = { _ in
                        streamTask.cancel()
                    }
                }
            }
        )
    }
}

private struct LiveDependencies {
    @Dependency(\.capabilitySessions) var capabilitySessions
    @Dependency(\.historySyncStateClient) var historySyncStateClient: any HistorySyncStateClientType
    @Dependency(\.appSettings) var appSettings: AppSettingsDependency
}

private enum HistoryPipelineClientKey: DependencyKey {
    static var liveValue: HistoryPipelineClient { .live() }
    static var testValue: HistoryPipelineClient { .unimplemented }
    static var previewValue: HistoryPipelineClient { .live() }
}

extension DependencyValues {
    var historyPipeline: HistoryPipelineClient {
        get { self[HistoryPipelineClientKey.self] }
        set { self[HistoryPipelineClientKey.self] = newValue }
    }
}

private actor HistoryPipelineActor {
    private let logger: Logger
    private let capabilitySessions: CapabilitySessionsClient
    private let historySyncState: any HistorySyncStateClientType
    private let appSettings: AppSettingsDependency

    private var continuations: [UUID: AsyncStream<HistoryPipelineEvent>.Continuation] = [:]
    private var observationTask: Task<Void, Never>?
    private var currentHook: DisconnectHookToken?
    private var latestSessionState: SessionState?

    init(
        logger: Logger,
        capabilitySessions: CapabilitySessionsClient,
        historySyncState: any HistorySyncStateClientType,
        appSettings: AppSettingsDependency
    ) {
        self.logger = logger
        self.capabilitySessions = capabilitySessions
        self.historySyncState = historySyncState
        self.appSettings = appSettings
    }

    func events() -> AsyncStream<HistoryPipelineEvent> {
        if observationTask == nil {
            observationTask = Task { await self.observeHistorySession() }
        }
        return AsyncStream { continuation in
            let id = UUID()
            continuations[id] = continuation
            continuation.onTermination = { _ in
                Task { await self.removeContinuation(id) }
            }
        }
    }

    private func removeContinuation(_ id: UUID) {
        continuations.removeValue(forKey: id)
    }

    private func observeHistorySession() async {
        let stream = capabilitySessions.observe(.history)
        for await state in stream {
            await handleSessionStateChanged(state)
        }
    }

    private func handleSessionStateChanged(_ state: SessionState) async {
        let previousProviderId = latestSessionState?.provider?.id
        let previousPhase = latestSessionState?.phase ?? .idle
        latestSessionState = state

        await updateDisconnectHook(for: state)

        guard await shouldProcessSyncs() else { return }

        let newProviderId = state.provider?.id
        let newPhase = state.phase

        if let newProviderId, newProviderId != previousProviderId {
            await requestSync(resetState: true)
            return
        }

        if newPhase == .connected, previousPhase != .connected, state.provider != nil {
            await requestSync(resetState: false)
        }
    }

    private func updateDisconnectHook(for state: SessionState) async {
        let hasActiveSession = state.provider != nil
        let connectionId = state.connectionId

        if let token = currentHook,
           hasActiveSession == false || token.connectionId != connectionId {
            await capabilitySessions.removeBeforeDisconnectHook(token)
            currentHook = nil
        }

        guard hasActiveSession,
              let connectionId,
              currentHook?.connectionId != connectionId else {
            return
        }

        let capabilitySessions = capabilitySessions
        currentHook = await capabilitySessions.addBeforeDisconnectHook(.history) {
            guard let reason = CapabilitySessionDisconnectContext.current?.reason else { return }
            await self.handleBeforeDisconnect(reason)
        }
    }

    private func handleBeforeDisconnect(_ reason: SessionDisconnectReason) async {
        guard reason == .selectionChanged || reason == .explicitReset else { return }
        guard latestSessionState?.provider != nil else { return }
        guard await shouldProcessSyncs() else { return }
        await requestSync(resetState: true)
    }

    private func requestSync(resetState: Bool) async {
        if resetState {
            do {
                try await historySyncState.resetState()
            } catch {
                logger.error(
                    "history_sync_reset_failed",
                    metadata: ["error": .string(String(describing: error))]
                )
            }
        }

        broadcast(.syncRequested(resetState: resetState))
    }

    private func shouldProcessSyncs() async -> Bool {
        await MainActor.run {
            appSettings().withState(\.isLocalRealtimeServerEnabled) == false
        }
    }

    private func broadcast(_ event: HistoryPipelineEvent) {
        for continuation in continuations.values {
            continuation.yield(event)
        }
    }

    deinit {
        observationTask?.cancel()
        let hook = currentHook
        if let hook {
            let client = capabilitySessions
            Task {
                await client.removeBeforeDisconnectHook(hook)
            }
        }
        for continuation in continuations.values {
            continuation.finish()
        }
        continuations.removeAll()
    }
}
