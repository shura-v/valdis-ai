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
            capabilitySessions,
            capabilityStore,
            localMessageFacet,
            serverBackedMessageFacet,
            messages,
            uuid,
            appSettings
        ] send in
            var pendingItems = items
            let requestedCount = items.count
            if let stored = try? await messages.orderedMessages(conversationId, nil, false) {
                let persistedIds = Set(stored.map(\.id))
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
            let voiceGenderHint = await resolveVoiceGenderHint(
                capabilityStore: capabilityStore,
                capabilitySessions: capabilitySessions
            )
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
                    promptMode: promptMode,
                    voiceGenderHint: voiceGenderHint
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
                        promptMode: promptMode,
                        voiceGenderHint: voiceGenderHint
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
                    let payload = RealtimeErrorPayload(message: userFacingErrorMessage(error))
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
            let languageCode = await MainActor.run {
                appSettings().withState { $0.languageCode }
            }
            let submitRequest = ServerBackedMessageSubmitRequest(
                provider: provider,
                conversationID: conversationId,
                requestID: requestID,
                responseID: responseID,
                items: pendingItems,
                model: selection?.resourceID ?? "",
                params: selection?.params,
                promptMode: promptMode,
                languageCode: languageCode,
                voiceGenderHint: voiceGenderHint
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
                    let payload = RealtimeErrorPayload(message: userFacingErrorMessage(error))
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
                let payload = RealtimeErrorPayload(message: userFacingErrorMessage(error))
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
        state.isFlushInFlight = true
        let hasConnectedSession = state.hasConnectedSession
        return .run { [
            storageClient,
            conversationId,
            hasConnectedSession,
            sendLogger
        ] send in
            do {
                let pending = try await storageClient.tempHistory.pendingMessages(conversationId)
                let items = pending.map {
                    ConversationItemsCreateEvent.Item(
                        text: $0.text,
                        id: $0.id,
                        attachmentIDs: $0.attachmentIDs
                    )
                }
                if items.isEmpty {
                    sendLogger.debug(
                        "flush_resolved_no_pending",
                        metadata: sendMetadata(
                            conversationId: conversationId,
                            extra: ["pending_count": .string("0")]
                        )
                    )
                    await send(._flushResolved(conversationId))
                    return
                }

                sendLogger.debug(
                    "flush_pending_ready",
                    metadata: sendMetadata(
                        conversationId: conversationId,
                        extra: [
                            "pending_count": .string("\(items.count)"),
                            "is_connected": .bool(hasConnectedSession)
                        ]
                    )
                )

                await send(
                    ._flushPrepared(
                        conversationId,
                        items
                    )
                )
            } catch {
                sendLogger.error(
                    "flush_failed_pending_fetch",
                    metadata: sendMetadata(
                        conversationId: conversationId,
                        extra: ["error": .string(String(describing: error))]
                    )
                )
                await send(._flushDeferred(conversationId))
            }
        }
    }
}
