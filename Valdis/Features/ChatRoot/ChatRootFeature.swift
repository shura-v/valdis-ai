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
        init(
            list: ChatListFeature.State = .init(),
            conversation: ChatConversationFeature.State = .init(),
            session: SessionCoordinator.State = .init(),
            realtimeObserver: RealtimeObserverFeature.State = .init()
        ) {
            self.list = list
            self.conversation = conversation
            self.session = session
            self.realtimeObserver = realtimeObserver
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
    }

    @Dependency(\.chatSettings) var chatSettings
    @Dependency(\.historyPipeline) var historyPipeline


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
                    historyPipelineEffect()
                )

            case .onDisappear:
                return .merge(
                    .send(.session(.detach)),
                    .send(.realtimeObserver(.stop)),
                    .cancel(id: CancelID.historyPipeline)
                )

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

            case .list, .conversation:
                return .none

            case .session:
                return .none

            case let .realtimeObserver(.delegate(delegateAction)):
                switch delegateAction {
                case .didOpen:
                    return .send(.list(.agent(.didOpen)))
                case .didClose:
                    return .send(.list(.agent(.didClose)))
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
}

extension ChatRootFeature {
    @Reducer
    struct SessionCoordinator {
        @ObservableState
        struct State: Equatable {
            var activeConversationID: UUID?
            var activeDescriptor: ProviderDescriptor?
            var conversationAuthority: ConversationAuthority?
            var isBootstrapping = false
            var lifecycleSteps: [SessionLifecycleStep] = []
            var keepAlive = SessionKeepAliveFeature.State()

            init(
                activeConversationID: UUID? = nil,
                activeDescriptor: ProviderDescriptor? = nil,
                conversationAuthority: ConversationAuthority? = nil,
                isBootstrapping: Bool = false,
                lifecycleSteps: [SessionLifecycleStep] = [],
                keepAlive: SessionKeepAliveFeature.State = .init()
            ) {
                self.activeConversationID = activeConversationID
                self.activeDescriptor = activeDescriptor
                self.conversationAuthority = conversationAuthority
                self.isBootstrapping = isBootstrapping
                self.lifecycleSteps = lifecycleSteps
                self.keepAlive = keepAlive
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
            case keepAlive(SessionKeepAliveFeature.Action)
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
        @available(*, deprecated, message: "Legacy capability registry will be removed after v2 migration.")
        @Dependency(\.legacyCapabilitySessions) private var capabilitySessions
        @Dependency(\.chat) private var chatClient

        private let logger = Logger(label: "ChatRoot.SessionCoordinator")

        var body: some ReducerOf<Self> {
            Reduce { state, action in
                switch action {
                case let .conversationChanged(conversationID):
                    return Effect<Action>.send(.bootstrap(conversationID: conversationID))

                case let .bootstrap(conversationID):
                    return bootstrapEffect(conversationID: conversationID)

                case let .attach(conversationID, descriptor, authority):
                    state.activeConversationID = conversationID
                    state.activeDescriptor = descriptor
                    state.conversationAuthority = authority
                    state.isBootstrapping = true
                    state.lifecycleSteps.removeAll()

                    var effects: [Effect<Action>] = []

                    if descriptor.connectionType != .onDevice {
                        effects.append(.send(.keepAlive(.ensure(descriptor))))
                    } else {
                        effects.append(.send(.keepAlive(.clear)))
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
                        state.activeConversationID = nil
                        state.activeDescriptor = nil
                        state.conversationAuthority = nil
                        state.isBootstrapping = false
                        state.lifecycleSteps.removeAll()
                        return .send(.keepAlive(.clear))
                    }

                    state.activeConversationID = nil
                    state.activeDescriptor = descriptor
                    state.conversationAuthority = authority
                    state.isBootstrapping = false
                    state.lifecycleSteps.removeAll()

                    var effects: [Effect<Action>] = []

                    if descriptor.connectionType != .onDevice {
                        effects.append(.send(.keepAlive(.ensure(descriptor))))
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
                    state.activeDescriptor = nil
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

                let descriptor = ProviderDescriptor(
                    id: provider.id,
                    kind: provider.kind,
                    baseURL: provider.baseURL,
                    keychainRef: provider.keychainRef,
                    credentials: nil,
                    authKind: provider.authKind
                )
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

    @Reducer
    struct SessionKeepAliveFeature {
        @ObservableState
        struct State: Equatable {
            var activeDescriptor: ProviderDescriptor?
            var pendingDescriptor: ProviderDescriptor?

            init(
                activeDescriptor: ProviderDescriptor? = nil,
                pendingDescriptor: ProviderDescriptor? = nil
            ) {
                self.activeDescriptor = activeDescriptor
                self.pendingDescriptor = pendingDescriptor
            }
        }

        @CasePathable
        enum Action: Equatable {
            case ensure(ProviderDescriptor)
            case clear
            case _retain(ProviderDescriptor)
            case _release(ProviderDescriptor)
            case _retained(ProviderDescriptor)
            case _released(ProviderDescriptor)
            case _failed(ProviderDescriptor, String)
        }

        @Dependency(\.sessionKeepAlive) private var sessionKeepAlive

        private let logger = Logger(label: "ChatRoot.SessionKeepAlive")

        var body: some ReducerOf<Self> {
            Reduce { state, action in
                switch action {
                case let .ensure(descriptor):
                    if descriptor.connectionType == .onDevice {
                        state.pendingDescriptor = nil
                        guard let active = state.activeDescriptor else { return .none }
                        return .send(._release(active))
                    }

                    if state.activeDescriptor == descriptor {
                        state.pendingDescriptor = nil
                        return .none
                    }

                    if state.pendingDescriptor == descriptor {
                        return .none
                    }

                    state.pendingDescriptor = descriptor
                    var effects: [Effect<Action>] = []
                    if let active = state.activeDescriptor {
                        effects.append(.send(._release(active)))
                    }
                    effects.append(.send(._retain(descriptor)))
                    return .merge(effects)

                case .clear:
                    state.pendingDescriptor = nil
                    guard let active = state.activeDescriptor else { return .none }
                    return .send(._release(active))

                case let ._retain(descriptor):
                    return .run { [sessionKeepAlive] send in
                        do {
                            try await sessionKeepAlive.retain(descriptor)
                            await send(._retained(descriptor))
                        } catch {
                            await send(
                                ._failed(
                                    descriptor,
                                    String(describing: error)
                                )
                            )
                        }
                    }

                case let ._release(descriptor):
                    return .run { [sessionKeepAlive] send in
                        await sessionKeepAlive.release(descriptor)
                        await send(._released(descriptor))
                    }

                case let ._retained(descriptor):
                    if state.pendingDescriptor == descriptor || state.activeDescriptor == descriptor {
                        state.activeDescriptor = descriptor
                        if state.pendingDescriptor == descriptor {
                            state.pendingDescriptor = nil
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
                    return .send(._release(descriptor))

                case let ._released(descriptor):
                    if state.activeDescriptor == descriptor {
                        state.activeDescriptor = nil
                    }
                    if state.pendingDescriptor == descriptor {
                        state.pendingDescriptor = nil
                    }
                    return .none

                case let ._failed(descriptor, message):
                    if state.activeDescriptor == descriptor {
                        state.activeDescriptor = nil
                    }
                    if state.pendingDescriptor == descriptor {
                        state.pendingDescriptor = nil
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
                }
            }
        }
    }
}
