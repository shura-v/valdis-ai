import ComposableArchitecture
import Foundation

extension ChatConversationFeature {
    func bootstrapSessionEffect(conversationId: UUID) -> Effect<Action> {
        .run { [chatSelection] send in
            guard Task.isCancelled == false else { return }
            let selectionContext = await chatSelection.llmContext()
            if let provider = selectionContext.provider {
                guard Task.isCancelled == false else { return }
                await send(
                    ._startSession(
                        conversationId: conversationId,
                        provider: provider,
                        startup: nil
                    )
                )
            } else {
                guard Task.isCancelled == false else { return }
                let payload = RealtimeErrorPayload(message: "Missing provider snapshot")
                await send(.sessionEvent(.error(payload)))
            }
        }
    }

    func historySyncEffect(
        conversationId: UUID
    ) -> Effect<Action> {
        .run { [history] send in
            let status = await history.syncConversation(conversationId)
            guard Task.isCancelled == false else { return }
            await Task.yield()
            guard Task.isCancelled == false else { return }
            await send(._historySyncFinished(conversationId, status))
        }
        .cancellable(id: CancelID.historySync(conversationId), cancelInFlight: true)
    }

    func sessionSubscriptionEffect(
        conversationId _: UUID,
        provider: ProviderSnapshot,
        startup: SessionStartup?
    ) -> Effect<Action> {
        let startupOperations = startup?.queueOperations ?? []
        let recovery = startup?.recovery
        return .run { [capabilitySessions] send in
            do {
                try await capabilitySessions.withLlmSession { session, state in
                    if let providerID = state.provider?.id,
                       providerID != provider.id {
                        throw ProviderError.operationFailed("Mismatched provider for lease")
                    }

                    if startupOperations.isEmpty == false {
                        for operation in startupOperations {
                            await session.enqueueConversationOperation(operation)
                        }
                    }

                    if provider.conversationAuthority.requiresQueueing {
                        let flushResult = try await session.performServerBackedLifecycle(
                            attach: {},
                            hydrate: {}
                        )

                        if let flushResult, flushResult == .stalled, let recovery {
                            await send(
                                ._conversationCreationFailed(
                                    recovery.conversationId,
                                    "Conversation queue flush stalled"
                                )
                            )
                            return
                        }
                    }
                }
            } catch is CancellationError {
            } catch {
                let message = userFacingErrorMessage(error)
                if let recovery {
                    await send(
                        ._conversationCreationFailed(
                            recovery.conversationId,
                            message
                        )
                    )
                } else {
                    let payload = RealtimeErrorPayload(message: message)
                    await send(.sessionEvent(.error(payload)))
                }
                return
            }
        }
        .cancellable(id: CancelID.sessionStream, cancelInFlight: true)
    }

    func toolExecutionStatusEffect(conversationId: UUID) -> Effect<Action> {
        .run { [toolExecutionStatus] send in
            let stream = await toolExecutionStatus.observe(conversationId)
            for await statuses in stream {
                guard Task.isCancelled == false else { break }
                await send(._toolExecutionStatusUpdated(statuses))
            }
        }
        .cancellable(id: CancelID.toolExecutionStatus(conversationId), cancelInFlight: true)
    }
}
