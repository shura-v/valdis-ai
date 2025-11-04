import Foundation

extension HistoryClientActor {
    func registerReplayCandidates() async {
        pendingReplayConversations.formUnion(replayEligibleConversations)

        do {
            let snapshots = try await conversations.listOrderedByActivity()
            for snapshot in snapshots {
                if await historyState.hasCompletedInitialSync(for: snapshot.id) {
                    pendingReplayConversations.insert(snapshot.id)
                    replayEligibleConversations.insert(snapshot.id)
                }
            }
        } catch {
            logger.error(
                "history_replay_candidates_failed",
                metadata: [
                    "error": .string(String(describing: error))
                ]
            )
        }
    }

    func replayPendingConversations() async {
        guard Task.isCancelled == false else { return }
        guard isHistorySessionConnected else { return }
        guard pendingReplayConversations.isEmpty == false else { return }

        let conversations = Array(pendingReplayConversations)
        for conversationID in conversations {
            await replayConversation(conversationID)
        }
    }

    func replayConversation(_ conversationID: UUID) async {
        guard Task.isCancelled == false else { return }
        guard pendingReplayConversations.contains(conversationID) else { return }

        let state = await ensureConversationState(conversationID)
        guard state.hasCompletedInitialSync else {
            pendingReplayConversations.remove(conversationID)
            replayEligibleConversations.remove(conversationID)
            return
        }

        do {
            let snapshots = try await messages.orderedMessages(conversationID)
            let items = snapshots
                .filter { $0.isDeleted == false && $0.role == .user }
                .map { ConversationItemsCreateEvent.Item(text: $0.text, id: $0.id) }

            guard items.isEmpty == false else {
                pendingReplayConversations.remove(conversationID)
                return
            }

            let requestID = uuid.next()
            let event = ConversationItemsCreateEvent(
                request_id: requestID,
                conversation_id: conversationID,
                items: items
            )

            var isConnected = await MainActor.run {
                realtime.connectionState() == .connected
            }

            if isConnected == false {
                let connected = await realtime.waitUntilConnected(sessionPolicy.requestTimeout.historyTimeInterval)
                if connected == false {
                    logger.debug(
                        "history_replay_wait_for_connection_timeout",
                        metadata: [
                            "conversation_id": .string(conversationID.uuidString.lowercased())
                        ]
                    )
                    Task { [weak self] in
                        try? await Task.sleep(nanoseconds: 250_000_000)
                        await self?.replayPendingConversations()
                    }
                    return
                }
                isConnected = true
            }

            guard isConnected else { return }

            await MainActor.run {
                realtime.send(event)
            }

            pendingReplayConversations.remove(conversationID)

            logger.debug(
                "history_replay_dispatched",
                metadata: [
                    "conversation_id": .string(conversationID.uuidString.lowercased()),
                    "item_count": .stringConvertible(items.count),
                    "request_id": .string(requestID.uuidString.lowercased())
                ]
            )
        } catch {
            logger.error(
                "history_replay_failed",
                metadata: [
                    "conversation_id": .string(conversationID.uuidString.lowercased()),
                    "error": .string(String(describing: error))
                ]
            )
        }
    }
}
