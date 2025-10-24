import Foundation

final actor LegacyLlmCapabilityAdapter: LlmCapability {
    private let descriptor: ProviderDescriptor
    private let provider: any LLMProvider
    private let dateProvider: @Sendable () -> Date
    private let uuidProvider: @Sendable () -> UUID
    private let eventBufferLimit: Int

    private var continuation: AsyncStream<LlmSessionEvent>.Continuation?
    private var continuationIdentifier: ObjectIdentifier?
    private var responseTasks: [UUID: Task<Void, Never>] = [:]
    private var conversationSequences: [UUID: Int] = [:]
    private var hasEmittedConnected = false
    private var pendingEvents: [LlmSessionEvent] = []

    init(
        descriptor: ProviderDescriptor,
        provider: any LLMProvider,
        eventBufferLimit: Int = SessionPolicy().eventBufferLimit,
        dateProvider: @escaping @Sendable () -> Date = Date.init,
        uuidProvider: @escaping @Sendable () -> UUID = UUID.init
    ) {
        self.descriptor = descriptor
        self.provider = provider
        self.eventBufferLimit = eventBufferLimit
        self.dateProvider = dateProvider
        self.uuidProvider = uuidProvider
    }

    nonisolated var modelProvisioning: ModelProvisioning? { nil }
    nonisolated var conversationsFacet: LlmConversationsFacet? { NoopConversationsFacet() }

    nonisolated func listModels(_ request: LlmModelListRequest) async throws {
        try await performListModels(request)
    }

    nonisolated func createResponse(_ request: LlmInferenceRequest) async throws {
        try await performCreateResponse(request)
    }

    nonisolated func cancelResponse(_ cancellation: LlmResponseCancellation) async throws {
        try await performCancelResponse(cancellation)
    }

    nonisolated func events() -> AsyncStream<LlmSessionEvent> {
        AsyncStream(
            bufferingPolicy: .bufferingOldest(eventBufferLimit)
        ) { continuation in
            Task<Void, Never> { [weak self, continuation] in
                await self?.install(continuation: continuation)
            }
        }
    }

    nonisolated func teardown() async {
        await performTeardown()
    }
}

private extension LegacyLlmCapabilityAdapter {
    func performListModels(_ request: LlmModelListRequest) async throws {
        try Task.checkCancellation()
        let models = try await provider.listModels()
        let response = ServerBackedProviderModelListResponseEvent(
            requestID: request.requestID.uuidString,
            models: models.map { ServerBackedProviderModelListResponseEvent.Model(id: $0) }
        )
        emit(.providerModelListResponse(response))
    }

    func performCreateResponse(_ request: LlmInferenceRequest) async throws {
        try Task.checkCancellation()
        guard responseTasks[request.responseID] == nil else {
            throw ProviderError.operationFailed("Response already in flight for \(request.responseID)")
        }

        let stream = provider.startStreamingCompletion(
            model: request.modelID,
            promptParts: [request.prompt]
        )
        let descriptor = self.descriptor
        let dateProvider = self.dateProvider
        let uuidProvider = self.uuidProvider
        let task = Task<Void, Never> { [weak self, descriptor, dateProvider, uuidProvider, request] in
            guard let self else { return }
            await self.emit(
                .responseCreated(
                    ServerBackedLLMResponseCreatedEvent(
                        conversationID: request.conversationID,
                        responseID: request.responseID,
                        createdAt: dateProvider(),
                        model: request.modelID
                    )
                )
            )

            var accumulated = ""
            var didComplete = false

            do {
                responseLoop: for try await chunk in stream {
                    try Task.checkCancellation()
                    switch chunk {
                    case let .token(token):
                        accumulated.append(token.textChunk)
                    case .done:
                        didComplete = true
                        break responseLoop
                    }
                }

                try Task.checkCancellation()

                if Task.isCancelled {
                    throw CancellationError()
                }

                if didComplete == false {
                    didComplete = true
                }

                if didComplete {
                    let now = dateProvider()
                    let sequence = await self.nextSequence(for: request.conversationID)
                    let message = ServerBackedLLMMessageCreatedEvent(
                        conversationID: request.conversationID,
                        messageID: uuidProvider(),
                        seq: sequence,
                        role: .assistant,
                        text: accumulated,
                        createdAt: now,
                        updatedAt: now,
                        isDeleted: false
                    )
                    await self.emit(.messageCreated(message))

                    let completed = ServerBackedLLMResponseCompletedEvent(
                        conversationID: request.conversationID,
                        responseID: request.responseID,
                        updatedAt: now
                    )
                    await self.emit(.responseCompleted(completed))
                }
            } catch is CancellationError {
                let cancelled = ServerBackedLLMResponseCancelledEvent(
                    conversationID: request.conversationID,
                    responseID: request.responseID,
                    updatedAt: dateProvider()
                )
                await self.emit(.responseCancelled(cancelled))
            } catch {
                let failure = ServerBackedLLMResponseFailedEvent(
                    conversationID: request.conversationID,
                    responseID: request.responseID,
                    error: ServerBackedErrorEvent(
                        message: error.localizedDescription,
                        details: [
                            "providerKind": descriptor.kind.rawValue,
                            "connectionType": descriptor.connectionType.rawValue
                        ]
                    ),
                    updatedAt: dateProvider()
                )
                await self.emit(.responseFailed(failure))
            }

            await self.finishResponse(responseID: request.responseID)
        }

        responseTasks[request.responseID] = task
    }

    func performCancelResponse(_ cancellation: LlmResponseCancellation) async throws {
        try Task.checkCancellation()
        guard let task = responseTasks[cancellation.responseID] else {
            return
        }
        task.cancel()
    }

    func install(continuation: AsyncStream<LlmSessionEvent>.Continuation) {
        if continuationIdentifier != nil {
            continuationIdentifier = nil
            self.continuation?.finish()
        }

        let identifier = ObjectIdentifier(continuation as AnyObject)
        self.continuation = continuation
        continuationIdentifier = identifier
        continuation.onTermination = { [weak self] _ in
            Task<Void, Never> { [weak self] in
                await self?.handleTermination(for: identifier)
            }
        }

        if hasEmittedConnected == false {
            if pendingEvents.first == .connected {
                let event = pendingEvents.removeFirst()
                continuation.yield(event)
            } else {
                continuation.yield(.connected)
            }
            hasEmittedConnected = true
        }

        if pendingEvents.isEmpty == false {
            let events = pendingEvents
            pendingEvents.removeAll(keepingCapacity: true)
            for event in events {
                continuation.yield(event)
            }
        }
    }

    func performTeardown() async {
        continuation?.finish()
        continuation = nil
        handleTermination()
    }

    func emit(_ event: LlmSessionEvent) {
        if let continuation {
            continuation.yield(event)
            return
        }

        pendingEvents.append(event)
        if pendingEvents.count > eventBufferLimit {
            pendingEvents.removeFirst(pendingEvents.count - eventBufferLimit)
        }
    }

    func nextSequence(for conversationID: UUID) -> Int {
        let next = conversationSequences[conversationID, default: -1] + 1
        conversationSequences[conversationID] = next
        return next
    }

    func finishResponse(responseID: UUID) {
        responseTasks.removeValue(forKey: responseID)
    }

    func handleTermination(for terminatedIdentifier: ObjectIdentifier? = nil) {
        if let terminatedIdentifier, terminatedIdentifier != continuationIdentifier {
            return
        }

        for task in responseTasks.values {
            task.cancel()
        }
        responseTasks.removeAll()
        continuation = nil
        continuationIdentifier = nil
        hasEmittedConnected = false
        pendingEvents.removeAll(keepingCapacity: true)
    }
}
