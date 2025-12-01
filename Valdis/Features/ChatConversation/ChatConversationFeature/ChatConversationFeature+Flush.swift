import ComposableArchitecture
import Foundation
import Logging

extension ChatConversationFeature {
    func flushEffect(
        conversationId: UUID,
        items: [ConversationItemsCreateEvent.Item],
        isConnected: Bool,
        isLocalProvider: Bool,
        promptMode: PromptMode
    ) -> Effect<Action> {
        guard items.isEmpty == false else { return .none }
        return .run { [
            chatSelection,
            localMessageFacet,
            serverBackedMessageFacet,
            messages,
            uuid
        ] send in
            var pendingItems = items
            let requestedCount = items.count
            if let stored = try? await messages.orderedMessages(conversationId) {
                let persistedIds = Set(stored.map(\.id))
                let completed = pendingItems.filter { persistedIds.contains($0.id) }
                if completed.isEmpty == false {
                    await send(._pruneBuffered(conversationId, completed.map(\.id)))
                }
                pendingItems = pendingItems.filter { persistedIds.contains($0.id) == false }
            }

            sendLogger.debug(
                "flush_pending_ready",
                metadata: sendMetadata(
                    conversationId: conversationId,
                    extra: [
                        "requested_count": .string("\(requestedCount)"),
                        "ready_count": .string("\(pendingItems.count)")
                    ]
                )
            )

            guard pendingItems.isEmpty == false else {
                sendLogger.debug(
                    "flush_resolved_no_pending",
                    metadata: sendMetadata(conversationId: conversationId)
                )
                await send(._flushResolved(conversationId))
                return
            }

            let selectionContext = await chatSelection.llmContext()
            guard let provider = selectionContext.provider else {
                sendLogger.error(
                    "flush_failed_missing_provider",
                    metadata: sendMetadata(conversationId: conversationId)
                )
                return
            }
            let selection = selectionContext.selection
            let requestID = pendingItems.first?.id ?? uuid.next()
            let responseID = uuid.next()
            let batchMessageIDs = pendingItems
                .map { $0.id.uuidString.lowercased() }
                .joined(separator: ",")
            sendLogger.info(
                "flush_batch_ready",
                metadata: sendMetadata(
                    conversationId: conversationId,
                    extra: [
                        "message_ids": .string(batchMessageIDs),
                        "item_count": .string("\(pendingItems.count)")
                    ]
                )
            )

            if provider.conversationAuthority.isServerBacked == false {
                let ingestRequest = LocalMessageRequest(
                    session: nil,
                    conversationID: conversationId,
                    items: pendingItems,
                    params: selection?.params,
                    source: .ui,
                    promptMode: promptMode
                )

                do {
                    sendLogger.info(
                        "local_submit_started",
                        metadata: sendMetadata(
                            conversationId: conversationId,
                            extra: ["item_count": .string("\(pendingItems.count)")]
                        )
                    )
                    try await localMessageFacet.ingest(ingestRequest)
                    let responseRequest = LocalMessageRequest(
                        session: nil,
                        conversationID: conversationId,
                        items: [],
                        model: selection?.resourceID,
                        params: selection?.params,
                        source: .ui,
                        replyTo: pendingItems.last?.id,
                        requestID: requestID,
                        responseID: responseID,
                        promptMode: promptMode
                    )
                    let messageIds = pendingItems.map(\.id)
                    await send(
                        ._localSubmissionFinished(
                            conversationId,
                            messageIds
                        )
                    )
                    try await localMessageFacet.startResponse(responseRequest)
                    sendLogger.info(
                        "local_submit_finished",
                        metadata: sendMetadata(
                            conversationId: conversationId,
                            extra: ["item_count": .string("\(pendingItems.count)")]
                        )
                    )
                } catch {
                    sendLogger.error(
                        "local_submit_failed",
                        metadata: sendMetadata(
                            conversationId: conversationId,
                            extra: ["error": .string(error.localizedDescription)]
                        )
                    )
                    let payload = RealtimeErrorPayload(message: error.localizedDescription)
                    await send(.sessionEvent(.error(payload)))
                    await send(._localSubmissionFailed(conversationId))
                }
                return
            }

            if provider.requiresConnection && isConnected == false {
                sendLogger.debug(
                    "flush_deferred_waiting_connection",
                    metadata: sendMetadata(
                        conversationId: conversationId,
                        extra: ["requires_connection": .bool(true)]
                    )
                )
                await send(._flushDeferred(conversationId))
                return
            }
            let submitRequest = ServerBackedMessageSubmitRequest(
                provider: provider,
                conversationID: conversationId,
                requestID: requestID,
                responseID: responseID,
                items: pendingItems,
                model: selection?.resourceID ?? "",
                params: selection?.params,
                promptMode: promptMode
            )
            do {
                sendLogger.info(
                    "server_submit_started",
                    metadata: sendMetadata(
                        conversationId: conversationId,
                        extra: [
                            "item_count": .string("\(pendingItems.count)"),
                            "provider_id": .string(provider.id.uuidString.lowercased())
                        ]
                    )
                )
                let result = try await serverBackedMessageFacet.submit(submitRequest)
                sendLogger.info(
                    "server_submit_finished",
                    metadata: sendMetadata(
                        conversationId: conversationId,
                        extra: [
                            "message_count": .string("\(result.messageIDs.count)"),
                            "provider_id": .string(provider.id.uuidString.lowercased())
                        ]
                    )
                )
                await send(
                    ._serverSubmissionFinished(
                        conversationId,
                        result.messageIDs
                    )
                )
            } catch let error as InferenceSessionsError {
                switch error {
                case .sessionUnavailable, .sessionNotConnected:
                    sendLogger.debug(
                        "server_submit_deferred_session_unavailable",
                        metadata: sendMetadata(
                            conversationId: conversationId,
                            extra: ["provider_id": .string(provider.id.uuidString.lowercased())]
                        )
                    )
                    await send(._flushDeferred(conversationId))
                default:
                    sendLogger.error(
                        "server_submit_failed",
                        metadata: sendMetadata(
                            conversationId: conversationId,
                            extra: [
                                "provider_id": .string(provider.id.uuidString.lowercased()),
                                "error": .string(String(describing: error))
                            ]
                        )
                    )
                    let payload = RealtimeErrorPayload(message: String(describing: error))
                    await send(.sessionEvent(.error(payload)))
                }
            } catch {
                sendLogger.error(
                    "server_submit_failed",
                    metadata: sendMetadata(
                        conversationId: conversationId,
                        extra: [
                            "provider_id": .string(provider.id.uuidString.lowercased()),
                            "error": .string(String(describing: error))
                        ]
                    )
                )
                let payload = RealtimeErrorPayload(message: String(describing: error))
                await send(.sessionEvent(.error(payload)))
            }
        }
        .cancellable(
            id: CancelID.flush(conversationId),
            cancelInFlight: isLocalProvider == false
        )
    }

    func flushBufferedIfNeeded(state: inout State, conversationId: UUID) -> Effect<Action> {
        guard state.isFlushInFlight == false else { return .none }
        let bufferedMessages = state.bufferedMessages
            .values
            .filter { $0.conversationId == conversationId }
            .sorted(by: { $0.order < $1.order })
        guard bufferedMessages.isEmpty == false else { return .none }
        let buffered = bufferedMessages.map(\.payload)
        let promptMode = state.promptMode
        state.isFlushInFlight = true
        let hasConnectedSession = state.hasConnectedSession
        let isLocalProvider = state.isLocalProvider
        sendLogger.debug(
            "flush_buffered_start",
            metadata: sendMetadata(
                conversationId: conversationId,
                extra: [
                    "buffered_count": .string("\(buffered.count)"),
                    "is_connected": .bool(hasConnectedSession)
                ]
            )
        )
        return flushEffect(
            conversationId: conversationId,
            items: buffered,
            isConnected: hasConnectedSession,
            isLocalProvider: isLocalProvider,
            promptMode: promptMode
        )
    }
}
