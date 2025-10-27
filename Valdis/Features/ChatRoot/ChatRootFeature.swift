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
        var session = SessionCoordinator.State()

        init(
            list: ChatListFeature.State = .init(),
            conversation: ChatConversationFeature.State = .init(),
            isObservingRealtime: Bool = false,
            session: SessionCoordinator.State = .init()
        ) {
            self.list = list
            self.conversation = conversation
            self.isObservingRealtime = isObservingRealtime
            self.session = session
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
    }

    @Dependency(\.chatRealtime) var chatRealtime
    @Dependency(\.chatSettings) var chatSettings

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
                guard state.isObservingRealtime else {
                    return detachEffect
                }
                state.isObservingRealtime = false
                return .merge([
                    .cancel(id: CancelID.realtimeOpened),
                    .cancel(id: CancelID.realtimeClosed),
                    .cancel(id: CancelID.realtimeEvents),
                    .cancel(id: CancelID.connectionProbe),
                    detachEffect
                ])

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

            case let .conversation(.setActiveConversation(conversationID)):
                return .send(.session(.conversationChanged(conversationID)))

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
            var historyMode: HistorySelectionMode?
            var isBootstrapping = false
            var lifecycleSteps: [SessionLifecycleStep] = []

            init(
                shell: ChatShellPrototype.State = .init(),
                activeConversationID: UUID? = nil,
                activeDescriptor: ProviderDescriptor? = nil,
                historyMode: HistorySelectionMode? = nil,
                isBootstrapping: Bool = false,
                lifecycleSteps: [SessionLifecycleStep] = []
            ) {
                self.shell = shell
                self.activeConversationID = activeConversationID
                self.activeDescriptor = activeDescriptor
                self.historyMode = historyMode
                self.isBootstrapping = isBootstrapping
                self.lifecycleSteps = lifecycleSteps
            }
        }

        enum Action: Equatable {
            case bootstrap(conversationID: UUID?)
            case conversationChanged(UUID?)
            case attach(conversationID: UUID, descriptor: ProviderDescriptor, historyMode: HistorySelectionMode)
            case lifecycleStep(SessionLifecycleStep)
            case lifecycleResponse(TaskResult<LifecycleCompletion>)
            case detach
            case providerSelectionChanged
            case history(ChatShellPrototype.Action)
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

        private enum CancelID: Hashable { case lifecycle }

        @Dependency(\.chatSelection) private var selection
        @Dependency(\.chatSettings) private var settings
        @Dependency(\.sessionRegistry) private var sessionRegistry
        @Dependency(\.chatWorkflow) private var chatWorkflow
        @Dependency(\.llmCapabilityFactory) private var capabilityFactory
        @Dependency(\.sessionPolicy) private var sessionPolicy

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

                case let .attach(conversationID, descriptor, historyMode):
                    let isSameTarget = state.activeConversationID == conversationID &&
                        state.activeDescriptor == descriptor &&
                        state.historyMode == historyMode

                    state.activeConversationID = conversationID
                    state.activeDescriptor = descriptor
                    state.historyMode = historyMode
                    state.isBootstrapping = true
                    state.lifecycleSteps.removeAll()

                    if isSameTarget, state.shell.conversationID == conversationID {
                        // Reattach to enforce lifecycle discipline even if target matches.
                    }

                    return .merge([
                        Effect<Action>.send(.history(.detach)),
                        lifecycleEffect(conversationID: conversationID, descriptor: descriptor)
                    ])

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

                    return Effect<Action>.send(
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
                    state.historyMode = nil
                    state.isBootstrapping = false
                    state.lifecycleSteps.removeAll()
                    return Effect<Action>.send(.history(.detach))

                case .providerSelectionChanged:
                    let sessionRegistry = self.sessionRegistry
                    let chatWorkflow = self.chatWorkflow
                    return .run { _ in
                        await sessionRegistry.reset(capability: .llm)
                        await chatWorkflow.reset()
                    }

                case .history:
                    return .none
                }
            }
        }

        private func bootstrapEffect(conversationID overrideConversationID: UUID?) -> Effect<Action> {
            .run { [selection, settings] send in
                async let descriptorTask = selection.llmProviderDescriptor()
                async let historyTask = selection.historySelection()

                let resolvedDescriptor = await descriptorTask
                let resolvedHistory = await historyTask

                let resolvedConversationID: UUID?
                if let overrideConversationID {
                    resolvedConversationID = overrideConversationID
                } else {
                    resolvedConversationID = await settings.activeConversationId()
                }

                guard let descriptor = resolvedDescriptor,
                      let conversationID = resolvedConversationID
                else {
                    await send(.detach)
                    return
                }

                let mode = resolvedHistory?.params?.mode ?? .local
                guard mode == .serverBacked else {
                    await send(.detach)
                    return
                }

                await send(.attach(
                    conversationID: conversationID,
                    descriptor: descriptor,
                    historyMode: mode
                ))
            }
        }

        private func lifecycleEffect(
            conversationID: UUID,
            descriptor: ProviderDescriptor
        ) -> Effect<Action> {
            .run { [
                sessionRegistry,
                capabilityFactory,
                sessionPolicy,
                logger
            ] send in
                let key = SessionKey(
                    capability: .llm,
                    providerID: descriptor.id,
                    descriptor: descriptor
                )

                do {
                    try await sessionRegistry.withSession(
                        key: key,
                        create: {
                            let capability = try await capabilityFactory.make(descriptor)
                            return LlmSession(
                                descriptor: descriptor,
                                capability: capability,
                                policy: sessionPolicy
                            )
                        },
                        onTeardown: { (session: LlmSession) async in
                            await session.teardown()
                        }
                    ) { session in
                        do {
                            let attach: @Sendable () async throws -> Void = {
                                await send(.lifecycleStep(.attach(conversationID)))
                            }
                            let hydrate: @Sendable () async throws -> Void = {
                                await send(.lifecycleStep(.hydrate(conversationID)))
                            }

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
                        } catch {
                            logger.error(
                                "performServerBackedLifecycle failed",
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
