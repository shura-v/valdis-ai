import Foundation

protocol HistorySyncBarrier: Sendable {
    func waitUntilSyncFinished(for conversationID: UUID) async
}

actor HistorySyncRequestDispatcher {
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
    private var activeConversations: Set<UUID> = []
    private var waiters: [UUID: [CheckedContinuation<Void, Never>]] = [:]
    private var inflightTasks: [UUID: Task<HistorySyncResponseEvent, Swift.Error>] = [:]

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
        if let existing = inflightTasks[conversationID] {
            return try await existing.value
        }

        activeConversations.insert(conversationID)

        let realtime = realtime
        let conversations = conversations
        let tempHistory = tempHistory
        let sessionPolicy = sessionPolicy
        let uuid = uuid

        let task = Task<HistorySyncResponseEvent, Swift.Error> {
            try await HistorySyncRequestDispatcher.executeSync(
                conversationID: conversationID,
                cursor: cursor,
                realtime: realtime,
                conversations: conversations,
                tempHistory: tempHistory,
                sessionPolicy: sessionPolicy,
                uuid: uuid
            )
        }
        inflightTasks[conversationID] = task

        defer { finishSync(for: conversationID) }

        return try await task.value
    }

    func waitUntilSyncFinished(for conversationID: UUID) async {
        guard activeConversations.contains(conversationID) else { return }
        await wait(for: conversationID)
    }
}

private extension HistorySyncRequestDispatcher {
    static func executeSync(
        conversationID: UUID,
        cursor: HistorySyncCursor,
        realtime: ChatRealtimeClient,
        conversations: StorageConversationsClient,
        tempHistory: StorageTempHistoryClient,
        sessionPolicy: SessionPolicy,
        uuid: IdGenerator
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

extension HistorySyncRequestDispatcher: HistorySyncBarrier {}

private extension HistorySyncRequestDispatcher {
    func finishSync(for conversationID: UUID) {
        inflightTasks.removeValue(forKey: conversationID)
        activeConversations.remove(conversationID)
        guard let continuations = waiters.removeValue(forKey: conversationID) else { return }
        for continuation in continuations {
            continuation.resume()
        }
    }

    func wait(for conversationID: UUID) async {
        await withCheckedContinuation { continuation in
            if waiters[conversationID] != nil {
                waiters[conversationID]?.append(continuation)
            } else {
                waiters[conversationID] = [continuation]
            }
        }
    }
}
