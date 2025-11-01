import Foundation

struct HistorySyncRequestDispatcher: Sendable {
    enum Error: Swift.Error, Equatable, Sendable {
        case connectionUnavailable
        case requestFailed(message: String, details: [String: String])
        case unexpectedAcknowledgement
    }

    private let realtime: ChatRealtimeClient
    private let conversations: StorageConversationsClient
    private let tempHistory: StorageTempHistoryClient
    private let sessionPolicy: SessionPolicy
    private let uuid: IdGenerator

    init(
        realtime: ChatRealtimeClient,
        conversations: StorageConversationsClient,
        tempHistory: StorageTempHistoryClient,
        sessionPolicy: SessionPolicy,
        uuid: IdGenerator
    ) {
        self.realtime = realtime
        self.conversations = conversations
        self.tempHistory = tempHistory
        self.sessionPolicy = sessionPolicy
        self.uuid = uuid
    }

    func sync(
        descriptor _: ProviderDescriptor,
        conversationID: UUID,
        cursor: HistorySyncCursor
    ) async throws -> HistorySyncResponseEvent {
        let isConnected = await MainActor.run {
            realtime.connectionState() == .connected
        }

        if isConnected == false {
            let connected = await realtime.waitUntilConnected(sessionPolicy.requestTimeout.timeInterval)
            guard connected else {
                throw Error.connectionUnavailable
            }
        }

        let requestID = uuid.next()
        let conversationSnapshot: ConversationSnapshot?
        do {
            conversationSnapshot = try await conversations.snapshot(conversationID)
        } catch {
            conversationSnapshot = nil
        }

        let pendingTempMessages = try await tempHistory.pendingMessages(conversationID)
        let pendingSnapshots = pendingTempMessages.map(MessageSnapshot.init(temp:))

        let request = HistorySyncRequestEvent(
            request_id: requestID,
            conversation_id: conversationID,
            cursor: cursor,
            messages: pendingSnapshots,
            conversation: conversationSnapshot
        )

        let responseEvent = try await realtime.emitWithAck(
            request,
            sessionPolicy.requestTimeout.timeInterval,
            { event in
                if let response = event as? HistorySyncResponseEvent {
                    return response.request_id == requestID
                }
                if let error = event as? ErrorEvent {
                    return error.error.details["request_id"]?.caseInsensitiveCompare(requestID.uuidString) == .orderedSame
                }
                return false
            },
            { event in
                guard let error = event as? ErrorEvent else { return nil }
                return Error.requestFailed(message: error.error.message, details: error.error.details)
            }
        )

        guard let response = responseEvent as? HistorySyncResponseEvent else {
            throw Error.unexpectedAcknowledgement
        }

        if pendingTempMessages.isEmpty == false {
            try await tempHistory.markMessagesAcknowledged(pendingTempMessages.map(\.id))
        }

        return response
    }
}

extension HistorySyncRequestDispatcher {
    static func live(
        realtime: ChatRealtimeClient,
        conversations: StorageConversationsClient,
        tempHistory: StorageTempHistoryClient,
        sessionPolicy: SessionPolicy,
        uuid: IdGenerator
    ) -> Self {
        Self(
            realtime: realtime,
            conversations: conversations,
            tempHistory: tempHistory,
            sessionPolicy: sessionPolicy,
            uuid: uuid
        )
    }
}

extension MessageSnapshot {
    init(temp: TempMessageSnapshot) {
        self.init(
            id: temp.id,
            conversationId: temp.conversationId,
            seq: 0,
            isDeleted: false,
            role: temp.role,
            text: temp.text,
            createdAt: temp.createdAt,
            updatedAt: temp.updatedAt
        )
    }
}

private extension Duration {
    var timeInterval: TimeInterval {
        let components = components
        let seconds = Double(components.seconds)
        let attoseconds = Double(components.attoseconds)
        return seconds + attoseconds / 1_000_000_000_000_000_000
    }
}
