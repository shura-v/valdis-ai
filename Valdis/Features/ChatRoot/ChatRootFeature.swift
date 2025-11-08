import ComposableArchitecture
import Foundation
import Logging

@Reducer
struct ChatRootFeature {
    @ObservableState
    struct State: Equatable {
        var list = ChatListFeature.State()
        var conversation = ChatConversationFeature.State()
        var session = SessionCoordinator.State()
        var realtimeObserver = RealtimeObserverFeature.State()
        var sessionState: SessionState?
        init(
            list: ChatListFeature.State = .init(),
            conversation: ChatConversationFeature.State = .init(),
            session: SessionCoordinator.State = .init(),
            realtimeObserver: RealtimeObserverFeature.State = .init(),
            sessionState: SessionState? = nil
        ) {
            self.list = list
            self.conversation = conversation
            self.session = session
            self.realtimeObserver = realtimeObserver
            self.sessionState = sessionState
        }
    }

    @CasePathable
    enum Action: Equatable {
        case onAppear
        case onDisappear
        case list(ChatListFeature.Action)
        case conversation(ChatConversationFeature.Action)
        case session(SessionCoordinator.Action)
        case realtimeObserver(RealtimeObserverFeature.Action)
        case _historyPipelineEvent(HistoryPipelineEvent)
        case sessionStateUpdated(SessionState)
    }

    @Dependency(\.chatSettings) var chatSettings
    @Dependency(\.historyPipeline) var historyPipeline
    @Dependency(\.capabilitySessions) var capabilitySessions
    @Dependency(\.capabilityPipelineState) var capabilityPipelineState


    var body: some ReducerOf<Self> {
        Reduce { state, action in
            switch action {
            case .onAppear:
                return .merge(
                    .send(.list(.onAppear)),
                    .run { [chatSettings] send in
                        let activeConversationId = await MainActor.run {
                            chatSettings.activeConversationId()
                        }
                        await send(.conversation(.setActiveConversation(activeConversationId)))
                    },
                    .send(.session(.bootstrap(conversationID: nil))),
                    .send(.realtimeObserver(.start)),
                    historyPipelineEffect(),
                    sessionStateObservationEffect()
                )

            case .onDisappear:
                return .merge(
                    .send(.session(.detach)),
                    .send(.realtimeObserver(.stop)),
                    .cancel(id: CancelID.historyPipeline),
                    .cancel(id: CancelID.sessionState)
                )

            case let .conversation(.delegate(delegateAction)):
                switch delegateAction {
                case .requestPrimarySync:
                    return .send(.list(.load))

                case let .conversationEvent(event):
                    return .send(.list(.conversationEvent(event)))
                }

            case .conversation(.requestHistory(shouldFlush: _)):
                return .send(
                    .session(
                        .bootstrap(conversationID: state.conversation.activeConversationId)
                    )
                )

            case .conversation(.sessionEvent(.error)):
                return .none

            case let .conversation(.setActiveConversation(conversationID)):
                return .send(.session(.conversationChanged(conversationID)))

            case .list, .conversation:
                return .none

            case .session:
                return .none

            case let .sessionStateUpdated(sessionState):
                state.sessionState = sessionState
                return .merge(
                    .send(.list(.sessionConnectivityChanged(sessionState))),
                    .send(.conversation(.sessionConnectivityChanged(sessionState)))
                )

            case let .realtimeObserver(.delegate(delegateAction)):
                switch delegateAction {
                case .didOpen:
                    return .none
                case .didClose:
                    return .none
                case .didReceiveEvent:
                    return .none
                }

            case .realtimeObserver:
                return .none

            case let ._historyPipelineEvent(.syncRequested(resetState)):
                _ = resetState
                return .merge(
                    .send(.list(.reload)),
                    .send(.conversation(.requestHistory(shouldFlush: false)))
                )
            case ._historyPipelineEvent:
                return .none
            }
        }

        Scope(state: \.list, action: \.list) {
            ChatListFeature()
        }
        Scope(state: \.conversation, action: \.conversation) {
            ChatConversationFeature()
        }
        Scope(state: \.session, action: \.session) {
            SessionCoordinator()
        }
        Scope(state: \.session.keepAlive, action: \.session.keepAlive) {
            SessionKeepAliveFeature()
        }
        Scope(state: \.realtimeObserver, action: \.realtimeObserver) {
            RealtimeObserverFeature()
        }
    }
}

private extension ChatRootFeature {
    enum CancelID: Hashable {
        case historyPipeline
        case sessionState
    }

    func historyPipelineEffect() -> Effect<Action> {
        .run { [historyPipeline] send in
            let stream = historyPipeline.events()
            for await event in stream {
                guard Task.isCancelled == false else { break }
                await send(._historyPipelineEvent(event))
            }
        }
        .cancellable(id: CancelID.historyPipeline, cancelInFlight: true)
    }

    func sessionStateObservationEffect() -> Effect<Action> {
        .run { [capabilityPipelineState] send in
            let stream = await capabilityPipelineState.observe(.llm)
            for await pipelineState in stream {
                guard Task.isCancelled == false else { break }
                let sessionState = makeSessionState(from: pipelineState)
                await send(.sessionStateUpdated(sessionState))
            }
        }
        .cancellable(id: CancelID.sessionState, cancelInFlight: true)
    }

    func makeSessionState(from pipeline: CapabilityPipelineFeature.PipelineState) -> SessionState {
        let phase: SessionPhase
        switch pipeline.transport.phase {
        case .idle:
            phase = .idle
        case .stopping:
            phase = .disconnecting
        case .connecting:
            phase = .connecting
        case .ready, .localReady:
            phase = .connected
        case .failed:
            phase = .failed
        case .blocked:
            phase = .idle
        }

        let failure = pipeline.transport.failure.map {
            SessionFailure(
                reason: nil,
                message: $0.displayMessage,
                occurredAt: $0.occurredAt
            )
        }

        return SessionState(
            capability: pipeline.capability,
            connectionId: pipeline.transport.connectionId,
            provider: pipeline.selection.provider,
            phase: phase,
            lastTransitionAt: .now,
            failure: failure
        )
    }
}

extension ChatRootFeature {
    @Reducer
    struct SessionCoordinator {
        @ObservableState
        struct State: Equatable {
            var activeConversationID: UUID?
            var activeProvider: ProviderSnapshot?
            var conversationAuthority: ConversationAuthority?
            var isBootstrapping = false
            var lifecycleSteps: [SessionLifecycleStep] = []
            var keepAlive = SessionKeepAliveFeature.State()

            init(
                activeConversationID: UUID? = nil,
                activeProvider: ProviderSnapshot? = nil,
                conversationAuthority: ConversationAuthority? = nil,
                isBootstrapping: Bool = false,
                lifecycleSteps: [SessionLifecycleStep] = [],
                keepAlive: SessionKeepAliveFeature.State = .init()
            ) {
                self.activeConversationID = activeConversationID
                self.activeProvider = activeProvider
                self.conversationAuthority = conversationAuthority
                self.isBootstrapping = isBootstrapping
                self.lifecycleSteps = lifecycleSteps
                self.keepAlive = keepAlive
            }
        }

        enum Action: Equatable {
            case bootstrap(conversationID: UUID?)
            case conversationChanged(UUID?)
            case attach(conversationID: UUID, provider: ProviderSnapshot, authority: ConversationAuthority)
            case attachKeepAlive(provider: ProviderSnapshot, authority: ConversationAuthority)
            case lifecycleStep(SessionLifecycleStep)
            case lifecycleResponse(TaskResult<LifecycleCompletion>)
            case detach
            case keepAlive(SessionKeepAliveFeature.Action)
        }

        struct LifecycleCompletion: Equatable {
            var conversationID: UUID
            var provider: ProviderSnapshot
            var flushResult: ConversationQueueFlushResult?
        }

        enum SessionLifecycleStep: Equatable {
            case attach(UUID)
            case hydrate(UUID)
            case flush(UUID, ConversationQueueFlushResult?)
        }

        struct SessionError: Error, Equatable {
            var conversationID: UUID?
            var message: String
        }

        private enum CancelID: Hashable {
            case lifecycle
        }

        @Dependency(\.chatSettings) private var settings
        @Dependency(\.chatSelection) private var chatSelection
        @Dependency(\.capabilitySessions) private var capabilitySessions
        @Dependency(\.chat) private var chatClient

        private let logger = Logger(label: "ChatRoot.SessionCoordinator")

        var body: some ReducerOf<Self> {
            Reduce { state, action in
                switch action {
                case let .conversationChanged(conversationID):
                    return Effect<Action>.send(.bootstrap(conversationID: conversationID))

                case let .bootstrap(conversationID):
                    return bootstrapEffect(conversationID: conversationID)

                case let .attach(conversationID, provider, authority):
                    state.activeConversationID = conversationID
                    state.activeProvider = provider
                    state.conversationAuthority = authority
                    state.isBootstrapping = true
                    state.lifecycleSteps.removeAll()

                    var effects: [Effect<Action>] = []

                    if provider.connectionType != .onDevice {
                        effects.append(.send(.keepAlive(.ensure(provider))))
                    } else {
                        effects.append(.send(.keepAlive(.clear)))
                    }

                    effects.append(
                        lifecycleEffect(
                            conversationID: conversationID,
                            provider: provider,
                            authority: authority
                        )
                    )
                    return .merge(effects)

                case let .attachKeepAlive(provider, authority):
                    let trimmedBaseURL = provider.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)

                    if trimmedBaseURL.isEmpty {
                        state.activeConversationID = nil
                        state.activeProvider = nil
                        state.conversationAuthority = nil
                        state.isBootstrapping = false
                        state.lifecycleSteps.removeAll()
                        return .send(.keepAlive(.clear))
                    }

                    state.activeConversationID = nil
                    state.activeProvider = provider
                    state.conversationAuthority = authority
                    state.isBootstrapping = false
                    state.lifecycleSteps.removeAll()

                    var effects: [Effect<Action>] = []

                    if provider.connectionType != .onDevice {
                        effects.append(.send(.keepAlive(.ensure(provider))))
                    } else {
                        effects.append(.send(.keepAlive(.clear)))
                    }

                    return .merge(effects)

                case let .lifecycleStep(step):
                    state.lifecycleSteps.append(step)
                    return .none

                case let .lifecycleResponse(.success(completion)):
                    state.isBootstrapping = false
                    guard state.activeConversationID == completion.conversationID,
                          state.activeProvider == completion.provider
                    else {
                        return .none
                    }

                    if let flushResult = completion.flushResult, flushResult == .stalled {
                        logger.warning(
                            "Conversation queue flush stalled",
                            metadata: ["conversationID": .string(completion.conversationID.uuidString)]
                        )
                        return .none
                    }

                    guard state.conversationAuthority?.isServerBacked == true else {
                        return .none
                    }

                    return .none

                case let .lifecycleResponse(.failure(error)):
                    state.isBootstrapping = false
                    if let sessionError = error as? SessionError {
                        logger.error(
                            "Failed to bootstrap session",
                            metadata: [
                                "conversationID": .string(sessionError.conversationID?.uuidString ?? "nil"),
                                "error": .string(sessionError.message)
                            ]
                        )
                    } else {
                        logger.error(
                            "Failed to bootstrap session",
                            metadata: [
                                "conversationID": .string("nil"),
                                "error": .string(String(describing: error))
                            ]
                        )
                    }
                    return .none

                case .detach:
                    state.activeConversationID = nil
                    state.activeProvider = nil
                    state.conversationAuthority = nil
                    state.isBootstrapping = false
                    state.lifecycleSteps.removeAll()
                    return .send(.keepAlive(.clear))

                case .keepAlive:
                    return .none

                }
            }
        }

        private func bootstrapEffect(conversationID overrideConversationID: UUID?) -> Effect<Action> {
            .run { [capabilitySessions, settings, chatSelection] send in
                async let sessionStateTask = capabilitySessions.current(.llm)
                async let llmContextTask = chatSelection.llmContext()

                let resolvedConversationID: UUID?
                if let overrideConversationID {
                    resolvedConversationID = overrideConversationID
                } else {
                    resolvedConversationID = await settings.activeConversationId()
                }

                let sessionState = await sessionStateTask
                let llmContext = await llmContextTask

                let provider: ProviderSnapshot?
                if let sessionProvider = sessionState?.provider {
                    provider = sessionProvider
                } else {
                    provider = llmContext.provider
                }

                guard let provider else {
                    await send(.detach)
                    return
                }

                let activeProvider = provider
                let authority = activeProvider.conversationAuthority

                if let conversationID = resolvedConversationID {
                    await send(.attach(
                        conversationID: conversationID,
                        provider: activeProvider,
                        authority: authority
                    ))
                } else {
                    let trimmedBaseURL = activeProvider.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
                    if trimmedBaseURL.isEmpty {
                        await send(.detach)
                    } else {
                        await send(.attachKeepAlive(provider: activeProvider, authority: authority))
                    }
                }
            }
        }

        private func lifecycleEffect(
            conversationID: UUID,
            provider: ProviderSnapshot,
            authority: ConversationAuthority
        ) -> Effect<Action> {
            .run { [capabilitySessions, logger] send in
                do {
                    try await capabilitySessions.withLlmLease(nil) { lease in
                        guard let leasedProvider = lease.state.provider else {
                            logger.error(
                                "Lease returned without provider",
                                metadata: [
                                    "conversationID": .string(conversationID.uuidString),
                                    "leaseId": .string(lease.token.leaseId.uuidString)
                                ]
                            )
                            throw SessionError(
                                conversationID: conversationID,
                                message: "LLM session missing provider snapshot"
                            )
                        }

                        guard leasedProvider.id == provider.id else {
                            logger.error(
                                "Lease provider does not match selection",
                                metadata: [
                                    "conversationID": .string(conversationID.uuidString),
                                    "leasedProvider.id": .string(leasedProvider.id.uuidString),
                                    "selectedProvider.id": .string(provider.id.uuidString)
                                ]
                            )
                            throw SessionError(
                                conversationID: conversationID,
                                message: "LLM session provider mismatch"
                            )
                        }

                        let attach: @Sendable () async throws -> Void = {
                            await send(.lifecycleStep(.attach(conversationID)))
                        }
                        let hydrate: @Sendable () async throws -> Void = {
                            await send(.lifecycleStep(.hydrate(conversationID)))
                        }

                        do {
                            if authority.requiresQueueing {
                                let flushResult = try await lease.session.performServerBackedLifecycle(
                                    attach: attach,
                                    hydrate: hydrate
                                )

                                await send(.lifecycleStep(.flush(conversationID, flushResult)))

                                await send(
                                    .lifecycleResponse(
                                        .success(
                                            LifecycleCompletion(
                                                conversationID: conversationID,
                                                provider: provider,
                                                flushResult: flushResult
                                            )
                                        )
                                    )
                                )
                            } else {
                                try await attach()
                                try await hydrate()

                                await send(.lifecycleStep(.flush(conversationID, nil)))

                                await send(
                                    .lifecycleResponse(
                                        .success(
                                            LifecycleCompletion(
                                                conversationID: conversationID,
                                                provider: provider,
                                                flushResult: nil
                                            )
                                        )
                                    )
                                )
                            }
                        } catch {
                            logger.error(
                                "Failed to perform lifecycle",
                                metadata: [
                                    "conversationID": .string(conversationID.uuidString),
                                    "error": .string(String(describing: error))
                                ]
                            )
                            throw SessionError(
                                conversationID: conversationID,
                                message: String(describing: error)
                            )
                        }
                    }
                } catch {
                    logger.error(
                        "Failed to acquire session",
                        metadata: [
                            "conversationID": .string(conversationID.uuidString),
                            "error": .string(String(describing: error))
                        ]
                    )
                    let sessionError: SessionError
                    if let error = error as? SessionError {
                        sessionError = error
                    } else {
                        sessionError = SessionError(
                            conversationID: conversationID,
                            message: String(describing: error)
                        )
                    }
                    await send(.lifecycleResponse(.failure(sessionError)))
                }
            }
            .cancellable(id: CancelID.lifecycle, cancelInFlight: true)
        }
    }

    @Reducer
    struct SessionKeepAliveFeature {
        @ObservableState
        struct State: Equatable {
            var activeProvider: ProviderSnapshot?
            var pendingProvider: ProviderSnapshot?

            init(
                activeProvider: ProviderSnapshot? = nil,
                pendingProvider: ProviderSnapshot? = nil
            ) {
                self.activeProvider = activeProvider
                self.pendingProvider = pendingProvider
            }
        }

        @CasePathable
        enum Action: Equatable {
            case ensure(ProviderSnapshot)
            case clear
            case _retain(ProviderSnapshot)
            case _release(ProviderSnapshot)
            case _retained(ProviderSnapshot)
            case _released(ProviderSnapshot)
            case _failed(ProviderSnapshot, String)
        }

        @Dependency(\.sessionKeepAlive) private var sessionKeepAlive

        private let logger = Logger(label: "ChatRoot.SessionKeepAlive")

        var body: some ReducerOf<Self> {
            Reduce { state, action in
                switch action {
                case let .ensure(provider):
                    if provider.connectionType == .onDevice {
                        state.pendingProvider = nil
                        guard let active = state.activeProvider else { return .none }
                        return .send(._release(active))
                    }

                    if state.activeProvider == provider {
                        state.pendingProvider = nil
                        return .none
                    }

                    if state.pendingProvider == provider {
                        return .none
                    }

                    state.pendingProvider = provider
                    var effects: [Effect<Action>] = []
                    if let active = state.activeProvider {
                        effects.append(.send(._release(active)))
                    }
                    effects.append(.send(._retain(provider)))
                    return .merge(effects)

                case .clear:
                    state.pendingProvider = nil
                    guard let active = state.activeProvider else { return .none }
                    return .send(._release(active))

                case let ._retain(provider):
                    return .run { [sessionKeepAlive] send in
                        do {
                            try await sessionKeepAlive.retain(provider)
                            await send(._retained(provider))
                        } catch {
                            await send(
                                ._failed(
                                    provider,
                                    String(describing: error)
                                )
                            )
                        }
                    }

                case let ._release(provider):
                    return .run { [sessionKeepAlive] send in
                        await sessionKeepAlive.release(provider)
                        await send(._released(provider))
                    }

                case let ._retained(provider):
                    if state.pendingProvider == provider || state.activeProvider == provider {
                        state.activeProvider = provider
                        if state.pendingProvider == provider {
                            state.pendingProvider = nil
                        }
                        return .none
                    }

                    logger.warning(
                        "Dropping stale keep-alive provider",
                        metadata: [
                            "providerID": .string(provider.id.uuidString),
                            "baseURL": .string(provider.baseURL)
                        ]
                    )
                    return .send(._release(provider))

                case let ._released(provider):
                    if state.activeProvider == provider {
                        state.activeProvider = nil
                    }
                    if state.pendingProvider == provider {
                        state.pendingProvider = nil
                    }
                    return .none

                case let ._failed(provider, message):
                    if state.activeProvider == provider {
                        state.activeProvider = nil
                    }
                    if state.pendingProvider == provider {
                        state.pendingProvider = nil
                    }
                    logger.error(
                        "Failed to establish keep-alive session",
                        metadata: [
                            "providerID": .string(provider.id.uuidString),
                            "baseURL": .string(provider.baseURL),
                            "error": .string(message)
                        ]
                    )
                    return .none
                }
            }
        }
    }
}
