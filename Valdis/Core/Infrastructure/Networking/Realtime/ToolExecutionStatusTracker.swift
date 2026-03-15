import Foundation

struct ToolExecutionStatus: Equatable, Sendable, Identifiable {
    let id: UUID
    let conversationID: UUID
    let toolName: String
    let displayName: String
    let startedAt: Date
}

actor ToolExecutionStatusTracker {
    private struct Observer {
        let id: UUID
        let conversationID: UUID
        let continuation: AsyncStream<[ToolExecutionStatus]>.Continuation
    }

    private var statusesByRequestID: [UUID: ToolExecutionStatus] = [:]
    private var observers: [UUID: Observer] = [:]

    func observe(conversationID: UUID) -> AsyncStream<[ToolExecutionStatus]> {
        AsyncStream { continuation in
            let observerID = UUID()
            let observer = Observer(
                id: observerID,
                conversationID: conversationID,
                continuation: continuation
            )
            observers[observerID] = observer
            continuation.yield(snapshot(conversationID: conversationID))
            continuation.onTermination = { [weak self] _ in
                Task { await self?.removeObserver(observerID) }
            }
        }
    }

    func snapshot(conversationID: UUID) -> [ToolExecutionStatus] {
        statusesByRequestID.values
            .filter { $0.conversationID == conversationID }
            .sorted { $0.startedAt < $1.startedAt }
    }

    func start(
        requestID: UUID,
        conversationID: UUID,
        toolName: String,
        displayName: String,
        startedAt: Date = .now
    ) {
        statusesByRequestID[requestID] = ToolExecutionStatus(
            id: requestID,
            conversationID: conversationID,
            toolName: toolName,
            displayName: displayName,
            startedAt: startedAt
        )
        notify(conversationID: conversationID)
    }

    func finish(requestID: UUID) {
        guard let status = statusesByRequestID.removeValue(forKey: requestID) else { return }
        notify(conversationID: status.conversationID)
    }

    private func notify(conversationID: UUID) {
        let snapshot = snapshot(conversationID: conversationID)
        for observer in observers.values where observer.conversationID == conversationID {
            observer.continuation.yield(snapshot)
        }
    }

    private func removeObserver(_ id: UUID) {
        observers[id] = nil
    }
}
