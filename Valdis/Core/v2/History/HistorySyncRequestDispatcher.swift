import Dependencies
import Foundation
import XCTestDynamicOverlay

protocol HistorySyncDispatching: Sendable {
    func sync(
        conversationID: UUID,
        cursor: HistorySyncCursor
    ) async throws -> HistorySyncResponseEvent
    func waitUntilSyncFinished(for conversationID: UUID) async
    func cancelSync(for conversationID: UUID) async
}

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
        conversationID: UUID,
        cursor: HistorySyncCursor
    ) async throws -> HistorySyncResponseEvent {
        if let existing = inflightTasks[conversationID] {
            return try await existing.value
        }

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
        guard inflightTasks[conversationID] != nil else { return }
        await wait(for: conversationID)
    }

    func cancelSync(for conversationID: UUID) async {
        if let task = inflightTasks.removeValue(forKey: conversationID) {
            task.cancel()
        }
        finishSync(for: conversationID)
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

extension HistorySyncRequestDispatcher: HistorySyncDispatching {}

private extension HistorySyncRequestDispatcher {
    func finishSync(for conversationID: UUID) {
        inflightTasks.removeValue(forKey: conversationID)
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

private struct HistorySyncDispatcherUnimplementedError: Error, Sendable {}

private struct UnimplementedHistorySyncDispatcher: HistorySyncDispatching {
    func sync(
        conversationID _: UUID,
        cursor _: HistorySyncCursor
    ) async throws -> HistorySyncResponseEvent {
        XCTFail("HistorySyncDispatcher.sync is unimplemented")
        throw HistorySyncDispatcherUnimplementedError()
    }

    func waitUntilSyncFinished(for _: UUID) async {
        XCTFail("HistorySyncDispatcher.waitUntilSyncFinished is unimplemented")
    }

    func cancelSync(for _: UUID) async {
        XCTFail("HistorySyncDispatcher.cancelSync is unimplemented")
    }
}

private enum HistorySyncDispatcherKey: DependencyKey {
    static let liveValue: any HistorySyncDispatching = UnimplementedHistorySyncDispatcher()
    static let testValue: any HistorySyncDispatching = UnimplementedHistorySyncDispatcher()
    static let previewValue: any HistorySyncDispatching = UnimplementedHistorySyncDispatcher()
}

extension DependencyValues {
    var historySyncDispatcher: any HistorySyncDispatching {
        get { self[HistorySyncDispatcherKey.self] }
        set { self[HistorySyncDispatcherKey.self] = newValue }
    }
}
