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

            guard let transport = activeTransport else {
                logger.debug(
                    "history_replay_missing_transport",
                    metadata: [
                        "conversation_id": .string(conversationID.uuidString.lowercased())
                    ]
                )
                return
            }

            let envelope = try RealtimeEventEnvelope(event)
            let command = TransportCommand(id: requestID, payload: .realtime(envelope))
            try await transport.send(command)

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
