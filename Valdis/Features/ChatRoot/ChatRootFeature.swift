import ComposableArchitecture
import Foundation
import Logging

@Reducer
struct ChatRootFeature {
    @ObservableState
    struct State: Equatable {
        var list = ChatListFeature.State()
        var conversation = ChatConversationFeature.State()
        var isObservingRealtime = false
        var isObservingHistorySession = false
        var session = SessionCoordinator.State()
        var historySessionState: SessionState?
        var historySessionProviderId: UUID?
        var historySessionConnectionId: UUID?
        var historySessionPhase: SessionPhase = .idle
        var historyDisconnectHookToken: DisconnectHookToken?

        init(
            list: ChatListFeature.State = .init(),
            conversation: ChatConversationFeature.State = .init(),
            isObservingRealtime: Bool = false,
            isObservingHistorySession: Bool = false,
            session: SessionCoordinator.State = .init(),
            historySessionState: SessionState? = nil,
            historySessionProviderId: UUID? = nil,
            historySessionConnectionId: UUID? = nil,
            historySessionPhase: SessionPhase = .idle,
            historyDisconnectHookToken: DisconnectHookToken? = nil
        ) {
            self.list = list
            self.conversation = conversation
            self.isObservingRealtime = isObservingRealtime
            self.isObservingHistorySession = isObservingHistorySession
            self.session = session
            self.historySessionState = historySessionState
            self.historySessionProviderId = historySessionProviderId
            self.historySessionConnectionId = historySessionConnectionId
            self.historySessionPhase = historySessionPhase
            self.historyDisconnectHookToken = historyDisconnectHookToken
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
        case session(SessionCoordinator.Action)
        case historySessionStateChanged(SessionState)
        case historyBeforeDisconnect(SessionDisconnectReason)
        case historyHookUpdated(DisconnectHookToken?)
        case historySyncRequested(resetState: Bool)
    }

    @Dependency(\.chatRealtime) var chatRealtime
    @Dependency(\.chatSettings) var chatSettings
    @Dependency(\.capabilitySessions) var capabilitySessions
    @Dependency(\.historySyncStateClient) var historySyncStateClient: any HistorySyncStateClientType
    @Dependency(\.appSettings) var appSettings

    private enum CancelID: Hashable {
        case realtimeOpened
        case realtimeClosed
        case realtimeEvents
        case connectionProbe
        case historySession
        case historySync
    }

    private let historyLogger = Logger(label: "ChatRoot.HistoryPipeline")

    var body: some ReducerOf<Self> {
        Reduce { state, action in
            switch action {
            case .onAppear:
                var effects: [Effect<Action>] = [
                    .send(.list(.onAppear))
                ]

                effects.append(
                    .run { [chatSettings] send in
                        let activeConversationId = await MainActor.run {
                            chatSettings.activeConversationId()
                        }
                        await send(.conversation(.setActiveConversation(activeConversationId)))
                    }
                )

                effects.append(
                    .send(.session(.bootstrap(conversationID: nil)))
                )

                if state.isObservingHistorySession == false {
                    state.isObservingHistorySession = true

                    effects.append(
                        .run { [capabilitySessions] send in
                            await withTaskCancellationHandler {
                                let stream = capabilitySessions.observe(.history)
                                for await sessionState in stream {
                                    await send(.historySessionStateChanged(sessionState))
                                }
                            } onCancel: {}
                        }
                        .cancellable(id: CancelID.historySession)
                    )
                }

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
                let detachEffect: Effect<Action> = .send(.session(.detach))
                var effects: [Effect<Action>] = [detachEffect]

                if state.isObservingRealtime {
                    state.isObservingRealtime = false
                    effects.append(contentsOf: [
                        .cancel(id: CancelID.realtimeOpened),
                        .cancel(id: CancelID.realtimeClosed),
                        .cancel(id: CancelID.realtimeEvents),
                        .cancel(id: CancelID.connectionProbe)
                    ])
                }

                if state.isObservingHistorySession {
                    state.isObservingHistorySession = false
                    effects.append(.cancel(id: CancelID.historySession))
                }

                if let token = state.historyDisconnectHookToken {
                    effects.append(
                        .run { [capabilitySessions] _ in
                            await capabilitySessions.removeBeforeDisconnectHook(token)
                        }
                    )
                    state.historyDisconnectHookToken = nil
                }

                state.historySessionState = nil
                state.historySessionProviderId = nil
                state.historySessionConnectionId = nil
                state.historySessionPhase = .idle

                return .merge(effects)

            case .realtimeOpened:
                return .send(.list(.agent(.didOpen)))

            case .realtimeClosed:
                return .send(.list(.agent(.didClose)))

            case .realtimeEvent:
                return .none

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

            case let .historySessionStateChanged(sessionState):
                state.historySessionState = sessionState

                var effects: [Effect<Action>] = []

                let previousProviderId = state.historySessionProviderId
                let previousConnectionId = state.historySessionConnectionId
                let previousPhase = state.historySessionPhase

                let newProviderId = sessionState.provider?.id
                let newConnectionId = sessionState.connectionId
                let newPhase = sessionState.phase
                let isServerBacked = sessionState.provider?.conversationAuthority.isServerBacked == true

                if let token = state.historyDisconnectHookToken,
                   token.connectionId != newConnectionId {
                    let tokenToRemove = token
                    effects.append(
                        .run { [capabilitySessions] _ in
                            await capabilitySessions.removeBeforeDisconnectHook(tokenToRemove)
                        }
                    )
                    state.historyDisconnectHookToken = nil
                }

                if let newConnectionId,
                   newConnectionId != previousConnectionId {
                    effects.append(
                        .run { [capabilitySessions] send in
                            guard let token = await capabilitySessions.addBeforeDisconnectHook(.history, {
                                guard let reason = CapabilitySessionDisconnectContext.current?.reason else { return }
                                await send(.historyBeforeDisconnect(reason))
                            }) else { return }
                            await send(.historyHookUpdated(token))
                        }
                    )
                }

                state.historySessionConnectionId = newConnectionId

                if isServerBacked {
                    let providerChanged = newProviderId != previousProviderId
                    if providerChanged, let _ = newProviderId {
                        effects.append(.send(.historySyncRequested(resetState: true)))
                    } else if newPhase == .connected,
                              previousPhase != .connected,
                              newProviderId == previousProviderId,
                              newProviderId != nil {
                        effects.append(.send(.historySyncRequested(resetState: false)))
                    }
                }

                state.historySessionProviderId = newProviderId
                state.historySessionPhase = newPhase

                return .merge(effects)

            case let .historyBeforeDisconnect(reason):
                state.historyDisconnectHookToken = nil

                guard reason == .selectionChanged || reason == .explicitReset else {
                    return .none
                }

                guard state.historySessionState?.provider?.conversationAuthority.isServerBacked == true else {
                    return .none
                }

                return .send(.historySyncRequested(resetState: true))

            case let .historyHookUpdated(token):
                state.historyDisconnectHookToken = token
                return .none

            case let .historySyncRequested(resetState):
                guard state.historySessionState?.provider?.conversationAuthority.isServerBacked == true else {
                    return .none
                }

                return .run { [historySyncStateClient, appSettings, historyLogger] send in
                    let isLocalServerEnabled = await MainActor.run {
                        appSettings().withState(\.isLocalRealtimeServerEnabled)
                    }

                    guard isLocalServerEnabled == false else { return }

                    if resetState {
                        do {
                            try await historySyncStateClient.resetState()
                        } catch {
                            historyLogger.error(
                                "Failed to reset history sync state",
                                metadata: ["error": .string(String(describing: error))]
                            )
                        }
                    }

                    await send(.list(.reload))
                    await send(.conversation(.requestHistory(shouldFlush: false)))
                }
                .cancellable(id: CancelID.historySync, cancelInFlight: true)

            case .list, .conversation:
                return .none

            case .session:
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
    }
}

extension ChatRootFeature {
    @Reducer
    struct SessionCoordinator {
        @ObservableState
        struct State: Equatable {
            var shell = ChatShellPrototype.State()
            var activeConversationID: UUID?
            var activeDescriptor: ProviderDescriptor?
            var conversationAuthority: ConversationAuthority?
            var isBootstrapping = false
            var lifecycleSteps: [SessionLifecycleStep] = []
            var keepAliveDescriptor: ProviderDescriptor?
            var pendingKeepAliveDescriptor: ProviderDescriptor?

            init(
                shell: ChatShellPrototype.State = .init(),
                activeConversationID: UUID? = nil,
                activeDescriptor: ProviderDescriptor? = nil,
                conversationAuthority: ConversationAuthority? = nil,
                isBootstrapping: Bool = false,
                lifecycleSteps: [SessionLifecycleStep] = [],
                keepAliveDescriptor: ProviderDescriptor? = nil,
                pendingKeepAliveDescriptor: ProviderDescriptor? = nil
            ) {
                self.shell = shell
                self.activeConversationID = activeConversationID
                self.activeDescriptor = activeDescriptor
                self.conversationAuthority = conversationAuthority
                self.isBootstrapping = isBootstrapping
                self.lifecycleSteps = lifecycleSteps
                self.keepAliveDescriptor = keepAliveDescriptor
                self.pendingKeepAliveDescriptor = pendingKeepAliveDescriptor
            }
        }

        enum Action: Equatable {
            case bootstrap(conversationID: UUID?)
            case conversationChanged(UUID?)
            case attach(conversationID: UUID, descriptor: ProviderDescriptor, authority: ConversationAuthority)
            case attachKeepAlive(descriptor: ProviderDescriptor, authority: ConversationAuthority)
            case lifecycleStep(SessionLifecycleStep)
            case lifecycleResponse(TaskResult<LifecycleCompletion>)
            case detach
            case history(ChatShellPrototype.Action)
            case establishKeepAlive(ProviderDescriptor)
            case releaseKeepAlive(ProviderDescriptor)
            case keepAliveEstablished(ProviderDescriptor)
            case keepAliveReleased(ProviderDescriptor)
            case keepAliveFailed(ProviderDescriptor, String)
        }

        struct LifecycleCompletion: Equatable {
            var conversationID: UUID
            var descriptor: ProviderDescriptor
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

        @Dependency(\.chatSelection) private var selection
        @Dependency(\.chatSettings) private var settings
        @Dependency(\.legacyCapabilitySessions) private var capabilitySessions
        @Dependency(\.chat) private var chatClient
        @Dependency(\.sessionKeepAlive) private var sessionKeepAlive

        private let logger = Logger(label: "ChatRoot.SessionCoordinator")

        var body: some ReducerOf<Self> {
            Scope(state: \.shell, action: \.history) {
                ChatShellPrototype()
            }

            Reduce { state, action in
                switch action {
                case let .conversationChanged(conversationID):
                    return Effect<Action>.send(.bootstrap(conversationID: conversationID))

                case let .bootstrap(conversationID):
                    return bootstrapEffect(conversationID: conversationID)

                case let .attach(conversationID, descriptor, authority):
                    let isSameTarget = state.activeConversationID == conversationID &&
                        state.activeDescriptor == descriptor &&
                        state.conversationAuthority == authority

                    state.activeConversationID = conversationID
                    state.activeDescriptor = descriptor
                    state.conversationAuthority = authority
                    state.isBootstrapping = true
                    state.lifecycleSteps.removeAll()

                    if isSameTarget, state.shell.conversationID == conversationID {
                        // Reattach to enforce lifecycle discipline even if target matches.
                    }

                    var effects: [Effect<Action>] = [
                        .send(.history(.detach))
                    ]

                    let shouldKeepAlive = descriptor.connectionType != .onDevice

                    if shouldKeepAlive {
                        if state.keepAliveDescriptor == descriptor {
                            state.pendingKeepAliveDescriptor = nil
                        } else if state.pendingKeepAliveDescriptor == descriptor {
                            // Already establishing; no-op.
                        } else {
                            state.pendingKeepAliveDescriptor = descriptor
                            if let existing = state.keepAliveDescriptor {
                                effects.append(.send(.releaseKeepAlive(existing)))
                            }
                            effects.append(.send(.establishKeepAlive(descriptor)))
                        }
                    } else {
                        state.pendingKeepAliveDescriptor = nil
                        if let existing = state.keepAliveDescriptor {
                            effects.append(.send(.releaseKeepAlive(existing)))
                        }
                    }

                    effects.append(
                        lifecycleEffect(
                            conversationID: conversationID,
                            descriptor: descriptor,
                            authority: authority
                        )
                    )
                    return .merge(effects)

                case let .attachKeepAlive(descriptor, authority):
                    let trimmedBaseURL = descriptor.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)

                    if trimmedBaseURL.isEmpty {
                        var effects: [Effect<Action>] = []
                        if let existing = state.keepAliveDescriptor {
                            effects.append(.send(.releaseKeepAlive(existing)))
                        }
                        state.activeConversationID = nil
                        state.activeDescriptor = nil
                        state.conversationAuthority = nil
                        state.keepAliveDescriptor = nil
                        state.pendingKeepAliveDescriptor = nil
                        state.isBootstrapping = false
                        state.lifecycleSteps.removeAll()
                        effects.append(.send(.history(.detach)))
                        return .merge(effects)
                    }

                    state.activeConversationID = nil
                    state.activeDescriptor = descriptor
                    state.conversationAuthority = authority
                    state.isBootstrapping = false
                    state.lifecycleSteps.removeAll()

                    var effects: [Effect<Action>] = [
                        .send(.history(.detach))
                    ]

                    let shouldKeepAlive = descriptor.connectionType != .onDevice

                    if shouldKeepAlive {
                        if state.keepAliveDescriptor == descriptor {
                            state.pendingKeepAliveDescriptor = nil
                        } else if state.pendingKeepAliveDescriptor == descriptor {
                            // Already establishing; no-op.
                        } else {
                            state.pendingKeepAliveDescriptor = descriptor
                            if let existing = state.keepAliveDescriptor {
                                effects.append(.send(.releaseKeepAlive(existing)))
                            }
                            effects.append(.send(.establishKeepAlive(descriptor)))
                        }
                    } else {
                        state.pendingKeepAliveDescriptor = nil
                        if let existing = state.keepAliveDescriptor {
                            effects.append(.send(.releaseKeepAlive(existing)))
                        }
                    }

                    return .merge(effects)

                case let .lifecycleStep(step):
                    state.lifecycleSteps.append(step)
                    return .none

                case let .lifecycleResponse(.success(completion)):
                    state.isBootstrapping = false
                    guard state.activeConversationID == completion.conversationID,
                          state.activeDescriptor == completion.descriptor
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

                    return .send(
                        .history(
                            .attach(
                                conversationID: completion.conversationID,
                                descriptor: completion.descriptor
                            )
                        )
                    )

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
                    state.activeDescriptor = nil
                    state.conversationAuthority = nil
                    state.isBootstrapping = false
                    state.lifecycleSteps.removeAll()
                    state.pendingKeepAliveDescriptor = nil
                    var effects: [Effect<Action>] = [
                        .send(.history(.detach))
                    ]
                    if let existing = state.keepAliveDescriptor {
                        effects.append(.send(.releaseKeepAlive(existing)))
                    }
                    return .merge(effects)

                case let .establishKeepAlive(descriptor):
                    return .run { [sessionKeepAlive] send in
                        do {
                            try await sessionKeepAlive.retain(descriptor)
                            await send(.keepAliveEstablished(descriptor))
                        } catch {
                            await send(
                                .keepAliveFailed(
                                    descriptor,
                                    String(describing: error)
                                )
                            )
                        }
                    }

                case let .releaseKeepAlive(descriptor):
                    if state.keepAliveDescriptor == descriptor {
                        state.keepAliveDescriptor = nil
                    }
                    if state.pendingKeepAliveDescriptor == descriptor {
                        state.pendingKeepAliveDescriptor = nil
                    }
                    return .run { [sessionKeepAlive] send in
                        await sessionKeepAlive.release(descriptor)
                        await send(.keepAliveReleased(descriptor))
                    }

                case let .keepAliveEstablished(descriptor):
                    if state.pendingKeepAliveDescriptor == descriptor || state.keepAliveDescriptor == descriptor {
                        state.keepAliveDescriptor = descriptor
                        if state.pendingKeepAliveDescriptor == descriptor {
                            state.pendingKeepAliveDescriptor = nil
                        }
                        return .none
                    }

                    logger.warning(
                        "Dropping stale keep-alive descriptor",
                        metadata: [
                            "providerID": .string(descriptor.id.uuidString),
                            "baseURL": .string(descriptor.baseURL)
                        ]
                    )
                    return .send(.releaseKeepAlive(descriptor))

                case let .keepAliveReleased(descriptor):
                    if state.keepAliveDescriptor == descriptor {
                        state.keepAliveDescriptor = nil
                    }
                    if state.pendingKeepAliveDescriptor == descriptor {
                        state.pendingKeepAliveDescriptor = nil
                    }
                    return .none

                case let .keepAliveFailed(descriptor, message):
                    if state.keepAliveDescriptor == descriptor {
                        state.keepAliveDescriptor = nil
                    }
                    if state.pendingKeepAliveDescriptor == descriptor {
                        state.pendingKeepAliveDescriptor = nil
                    }
                    logger.error(
                        "Failed to establish keep-alive session",
                        metadata: [
                            "providerID": .string(descriptor.id.uuidString),
                            "baseURL": .string(descriptor.baseURL),
                            "error": .string(message)
                        ]
                    )
                    return .none

                case .history:
                    return .none
                }
            }
        }

        private func bootstrapEffect(conversationID overrideConversationID: UUID?) -> Effect<Action> {
            .run { [selection, settings] send in
                async let contextTask = selection.llmContext()

                let resolvedConversationID: UUID?
                if let overrideConversationID {
                    resolvedConversationID = overrideConversationID
                } else {
                    resolvedConversationID = await settings.activeConversationId()
                }

                let selectionContext = await contextTask
                guard let provider = selectionContext.provider else {
                    await send(.detach)
                    return
                }

                let descriptor = ProviderDescriptor(snapshot: provider)
                let authority = provider.conversationAuthority

                if let conversationID = resolvedConversationID {
                    await send(.attach(
                        conversationID: conversationID,
                        descriptor: descriptor,
                        authority: authority
                    ))
                } else {
                    let trimmedBaseURL = descriptor.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
                    if trimmedBaseURL.isEmpty {
                        await send(.detach)
                    } else {
                        await send(.attachKeepAlive(descriptor: descriptor, authority: authority))
                    }
                }
            }
        }

        private func lifecycleEffect(
            conversationID: UUID,
            descriptor: ProviderDescriptor,
            authority: ConversationAuthority
        ) -> Effect<Action> {
            .run { [capabilitySessions, logger] send in
                do {
                    let session = try await capabilitySessions.llmSession()

                    do {
                        let attach: @Sendable () async throws -> Void = {
                            await send(.lifecycleStep(.attach(conversationID)))
                        }
                        let hydrate: @Sendable () async throws -> Void = {
                            await send(.lifecycleStep(.hydrate(conversationID)))
                        }

                        if authority.requiresQueueing {
                            let flushResult = try await session.performServerBackedLifecycle(
                                attach: attach,
                                hydrate: hydrate
                            )

                            await send(
                                .lifecycleStep(.flush(conversationID, flushResult))
                            )

                            await send(
                                .lifecycleResponse(
                                    .success(
                                        LifecycleCompletion(
                                            conversationID: conversationID,
                                            descriptor: descriptor,
                                            flushResult: flushResult
                                        )
                                    )
                                )
                            )
                        } else {
                            try await attach()
                            try await hydrate()

                            await send(
                                .lifecycleStep(.flush(conversationID, nil))
                            )

                            await send(
                                .lifecycleResponse(
                                    .success(
                                        LifecycleCompletion(
                                            conversationID: conversationID,
                                            descriptor: descriptor,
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
                        await send(
                            .lifecycleResponse(
                                .failure(
                                    SessionError(
                                        conversationID: conversationID,
                                        message: String(describing: error)
                                    )
                                )
                            )
                        )
                    }
                } catch {
                    logger.error(
                        "Failed to acquire session",
                        metadata: [
                            "conversationID": .string(conversationID.uuidString),
                            "error": .string(String(describing: error))
                        ]
                    )
                    await send(
                        .lifecycleResponse(
                            .failure(
                                SessionError(
                                    conversationID: conversationID,
                                    message: String(describing: error)
                                )
                            )
                        )
                    )
                }
            }
            .cancellable(id: CancelID.lifecycle, cancelInFlight: true)
        }
    }
}
