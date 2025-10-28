import Foundation
import Logging

enum ConversationQueueFlushResult: Equatable, Sendable {
    case completed
    case stalled
}

actor ConversationOperationQueue {
    private var operations: [ConversationOp] = []
    private let logger: Logger
    private let retryPolicy: SessionPolicy.RetryPolicy
    private let sleep: @Sendable (Duration) async throws -> Void
    private var isFlushing = false
    private var flushWaiters: [CheckedContinuation<Void, Never>] = []

    init(
        retryPolicy: SessionPolicy.RetryPolicy,
        clock: some Clock<Duration> & Sendable = ContinuousClock(),
        logger: Logger = Logger(label: "Sessions.ConversationOperationQueue")
    ) {
        self.retryPolicy = retryPolicy
        self.logger = logger
        let resolvedClock = clock
        self.sleep = { duration in
            try await resolvedClock.sleep(for: duration)
        }
    }

    func enqueue(_ operation: ConversationOp) {
        if let index = operations.firstIndex(where: { $0.matchesKindAndConversation(of: operation) }) {
            operations[index] = operation
            return
        }

        operations.append(operation)
    }

    func snapshot() -> [ConversationOp] {
        operations
    }

    func flush(using facet: LlmConversationsFacet) async throws -> ConversationQueueFlushResult {
        if isFlushing {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                flushWaiters.append(continuation)
            }
            return try await flush(using: facet)
        }

        isFlushing = true
        defer {
            isFlushing = false
            let waiters = flushWaiters
            flushWaiters.removeAll(keepingCapacity: true)
            for waiter in waiters {
                waiter.resume()
            }
        }

        while true {
            guard !operations.isEmpty else { return .completed }

            let operation = operations.removeFirst()
            var attempt = 0

            while true {
                do {
                    try Task.checkCancellation()
                    try await perform(operation, using: facet)
                    break
                } catch is CancellationError {
                    operations.insert(operation, at: 0)
                    throw CancellationError()
                } catch {
                    attempt += 1

                    if attempt >= retryPolicy.maximumAttempts {
                        operations.insert(operation, at: 0)
                        logExhaustion(for: operation, attempts: attempt, error: error)
                        return .stalled
                    }

                    let delay = delay(forRetryAttempt: attempt)
                    if delay > .zero {
                        do {
                            try await sleep(delay)
                        } catch is CancellationError {
                            operations.insert(operation, at: 0)
                            throw CancellationError()
                        }
                    }
                }
            }
        }
    }

    func recomputeActiveQueues(using facet: LlmConversationsFacet) async {
        await facet.recomputeActiveQueues()
    }
}

private extension ConversationOperationQueue {
    func perform(_ operation: ConversationOp, using facet: LlmConversationsFacet) async throws {
        switch operation {
        case let .create(id, title):
            try await facet.createConversation(id: id, title: title)
        case let .edit(id, title):
            try await facet.editConversation(id: id, title: title)
        case let .delete(id):
            try await facet.deleteConversation(id: id)
        }
    }

    func delay(forRetryAttempt attempt: Int) -> Duration {
        guard attempt > 0 else { return .zero }

        var accumulated = Duration.zero
        for _ in 0..<attempt {
            accumulated += retryPolicy.step
            if accumulated >= retryPolicy.maximumDelay {
                return retryPolicy.maximumDelay
            }
        }
        return accumulated
    }

    func logExhaustion(for operation: ConversationOp, attempts: Int, error: Error) {
        logger.warning(
            "Conversation operation retries exhausted",
            metadata: [
                "conversationId": .string(operation.conversationID.uuidString),
                "operation": .string(operation.logName),
                "attempts": .string(String(attempts)),
                "error": .string(String(describing: error))
            ]
        )
    }
}

private extension ConversationOp {
    var logName: String {
        switch self {
        case .create:
            return "create"
        case .edit:
            return "edit"
        case .delete:
            return "delete"
        }
    }

    func matchesKindAndConversation(of other: ConversationOp) -> Bool {
        switch (self, other) {
        case let (.create(lhsId, _), .create(rhsId, _)):
            return lhsId == rhsId
        case let (.edit(lhsId, _), .edit(rhsId, _)):
            return lhsId == rhsId
        case let (.delete(lhsId), .delete(rhsId)):
            return lhsId == rhsId
        default:
            return false
        }
    }
}
