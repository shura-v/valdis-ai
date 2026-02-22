import ComposableArchitecture
import Foundation
import Logging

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
            init(
                activeConversationID: UUID? = nil,
                activeProvider: ProviderSnapshot? = nil,
                conversationAuthority: ConversationAuthority? = nil,
                isBootstrapping: Bool = false,
                lifecycleSteps: [SessionLifecycleStep] = []
            ) {
                self.activeConversationID = activeConversationID
                self.activeProvider = activeProvider
                self.conversationAuthority = conversationAuthority
                self.isBootstrapping = isBootstrapping
                self.lifecycleSteps = lifecycleSteps
            }
        }

        enum Action: Equatable {
            case bootstrap(conversationID: UUID?)
            case conversationChanged(UUID?)
            case attach(conversationID: UUID, provider: ProviderSnapshot, authority: ConversationAuthority)
            case lifecycleStep(SessionLifecycleStep)
            case lifecycleResponse(TaskResult<LifecycleCompletion>)
            case detach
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

        internal enum CancelID: Hashable {
            case lifecycle
        }

        @Dependency(\.chatSettings) internal var settings
        @Dependency(\.chatSelection) internal var chatSelection
        @Dependency(\.capabilitySessions) internal var capabilitySessions

        internal let logger = Logger(label: "ChatRoot.SessionCoordinator")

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

                    return lifecycleEffect(
                        conversationID: conversationID,
                        provider: provider,
                        authority: authority
                    )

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
                    return .none

                }
            }
        }

        internal func bootstrapEffect(conversationID overrideConversationID: UUID?) -> Effect<Action> {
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

                guard let conversationID = resolvedConversationID else {
                    await send(.detach)
                    return
                }

                await send(.attach(
                    conversationID: conversationID,
                    provider: activeProvider,
                    authority: authority
                ))
            }
        }

        internal func lifecycleEffect(
            conversationID: UUID,
            provider: ProviderSnapshot,
            authority: ConversationAuthority
        ) -> Effect<Action> {
            .run { [capabilitySessions, logger] send in
                do {
                    try await capabilitySessions.withLlmSession { session, state in
                        guard let leasedProvider = state.provider else {
                            logger.error(
                                "Lease returned without provider",
                                metadata: [
                                    "conversationID": .string(conversationID.uuidString)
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
                                let flushResult = try await session.performServerBackedLifecycle(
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
}
