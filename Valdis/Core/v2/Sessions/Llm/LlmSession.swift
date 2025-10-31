import Foundation
import Logging

actor LlmSession {
    private struct Subscriber {
        var continuation: AsyncStream<LlmSessionEvent>.Continuation
    }

    private enum TerminationOutcome {
        case completed
        case failed(ServerBackedErrorEvent)
    }

    private let descriptor: ProviderDescriptor
    private let capability: LlmCapability
    private let policy: SessionPolicy
    private let conversationAuthority: ConversationAuthority
    private let conversationsFacet: LlmConversationsFacet?
    private let conversationQueue: ConversationOperationQueue?

    private var subscribers: [UUID: Subscriber] = [:]
    private var isConnected = false
    private var outcome: TerminationOutcome?
    private var eventTask: Task<Void, Never>?

    init(
        descriptor: ProviderDescriptor,
        capability: LlmCapability,
        policy: SessionPolicy,
        clock: some Clock<Duration> = ContinuousClock(),
        logger: Logger = Logger(label: "Sessions.LlmSession")
    ) {
        self.descriptor = descriptor
        self.capability = capability
        self.policy = policy
        let authority = descriptor.conversationAuthority
        conversationAuthority = authority
        if authority.requiresQueueing {
            if let facet = capability.conversationsFacet {
                conversationsFacet = facet
                conversationQueue = ConversationOperationQueue(
                    retryPolicy: policy.retryPolicy,
                    clock: clock,
                    logger: logger
                )
            } else {
                conversationsFacet = nil
                conversationQueue = nil
                logger.warning(
                    "Server-backed provider missing conversations facet",
                    metadata: [
                        "providerKind": .string(descriptor.kind.rawValue),
                        "baseURL": .string(descriptor.baseURL)
                    ]
                )
            }
        } else {
            conversationsFacet = capability.conversationsFacet
            conversationQueue = nil
        }
    }

    deinit {
        eventTask?.cancel()
    }

    func listModels(_ request: LlmModelListRequest) async throws {
        try Task.checkCancellation()
        try await capability.listModels(request)
    }

    func createResponse(_ request: LlmInferenceRequest) async throws {
        try Task.checkCancellation()
        try await capability.createResponse(request)
    }

    func cancelResponse(_ cancellation: LlmResponseCancellation) async throws {
        try Task.checkCancellation()
        try await capability.cancelResponse(cancellation)
    }

    func enqueueConversationOperation(_ operation: ConversationOp) async {
        guard conversationAuthority.requiresQueueing, let queue = conversationQueue else { return }
        await queue.enqueue(operation)
    }

    func pendingConversationOperations() async -> [ConversationOp] {
        guard let queue = conversationQueue else { return [] }
        return await queue.snapshot()
    }

    @discardableResult
    func performServerBackedLifecycle(
        attach: @escaping @Sendable () async throws -> Void,
        hydrate: @escaping @Sendable () async throws -> Void
    ) async throws -> ConversationQueueFlushResult? {
        let attachClosure = attach
        let hydrateClosure = hydrate
        try await attachClosure()
        try await hydrateClosure()

        guard conversationAuthority.requiresQueueing,
              let queue = conversationQueue,
              let facet = conversationsFacet else {
            return nil
        }

        let result = try await queue.flush(using: facet)
        if result == .completed {
            await queue.recomputeActiveQueues(using: facet)
        }
        return result
    }

    func events() -> AsyncStream<LlmSessionEvent> {
        let identifier = UUID()
        let (stream, continuation) = AsyncStream.makeStream(
            of: LlmSessionEvent.self,
            bufferingPolicy: .bufferingOldest(policy.eventBufferLimit)
        )

        continuation.onTermination = { [weak self] _ in
            _ = Task<Void, Never> { [weak self, identifier] in
                guard let self else { return }
                await self.removeSubscriber(id: identifier)
            }
        }

        // Register synchronously on the actor to avoid losing early events
        self.addSubscriber(id: identifier, continuation: continuation)
        self.startEventsIfNeeded()
        return stream
    }

    func teardown() async {
        let error = ServerBackedErrorEvent(
            message: "Session cancelled",
            details: [
                "providerKind": descriptor.kind.rawValue,
                "connectionType": descriptor.connectionType.rawValue
            ]
        )
        await finish(with: .failed(error), alreadyDeliveredError: false)
        eventTask?.cancel()
        eventTask = nil
    }
}

private extension LlmSession {
    func startEventsIfNeeded() {
        guard eventTask == nil else { return }
        let sessionCapability = capability
        let task = Task<Void, Never> { [weak self, sessionCapability] in
            let stream = sessionCapability.events()
            guard let self else { return }
            await self.consume(stream: stream)
        }
        eventTask = task
    }

    func consume(stream: AsyncStream<LlmSessionEvent>) async {
        for await event in stream {
            await broadcast(event)
        }
        await finish(with: .completed, alreadyDeliveredError: false)
    }

    func broadcast(_ event: LlmSessionEvent) async {
        guard outcome == nil else { return }

        switch event {
        case .connected:
            isConnected = true

        case .disconnected:
            isConnected = false

        case .error:
            isConnected = false

        case .providerTagsResponse,
             .conversationCreated,
             .conversationUpdated,
             .conversationDeleted,
             .conversationItemAdded,
             .responseCreated,
             .responseCompleted,
             .responseFailed,
             .responseCancelled,
             .unknown:
            break
        }

        for id in subscribers.keys {
            subscribers[id]?.continuation.yield(event)
        }

        if case let .error(error) = event {
            await finish(with: .failed(error), alreadyDeliveredError: true)
        }
    }

    func addSubscriber(
        id: UUID,
        continuation: AsyncStream<LlmSessionEvent>.Continuation
    ) {
        if let outcome {
            replayTermination(outcome, to: continuation)
            return
        }

        subscribers[id] = Subscriber(continuation: continuation)

        if isConnected {
            continuation.yield(.connected)
        }
    }

    func removeSubscriber(id: UUID) async {
        subscribers.removeValue(forKey: id)
    }

    private func finish(
        with outcome: TerminationOutcome,
        alreadyDeliveredError: Bool
    ) async {
        guard self.outcome == nil else { return }
        self.outcome = outcome

        let localSubscribers = subscribers
        subscribers.removeAll()

        switch outcome {
        case .completed:
            isConnected = false
            for subscriber in localSubscribers.values {
                subscriber.continuation.finish()
            }

        case let .failed(error):
            isConnected = false
            if !alreadyDeliveredError {
                for subscriber in localSubscribers.values {
                    subscriber.continuation.yield(.error(error))
                }
            }

            for subscriber in localSubscribers.values {
                subscriber.continuation.finish()
            }
        }
    }

    private func replayTermination(
        _ outcome: TerminationOutcome,
        to continuation: AsyncStream<LlmSessionEvent>.Continuation
    ) {
        switch outcome {
        case .completed:
            continuation.finish()

        case let .failed(error):
            continuation.yield(.error(error))
            continuation.finish()
        }
    }

    private func setEventTask(_ task: Task<Void, Never>) {
        self.eventTask = task
    }
}
