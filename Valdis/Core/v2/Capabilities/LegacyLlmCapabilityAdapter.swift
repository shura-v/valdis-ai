import Foundation
import Logging

private typealias MetadataValue = Logger.MetadataValue

private struct LegacyLlmLogMetadataContext: Sendable {
    let descriptor: ProviderDescriptor
    let conversationID: UUID?
    let responseID: UUID?

    init(
        descriptor: ProviderDescriptor,
        conversationID: UUID? = nil,
        responseID: UUID? = nil
    ) {
        self.descriptor = descriptor
        self.conversationID = conversationID
        self.responseID = responseID
    }

    func metadata(_ extra: Logger.Metadata = [:]) -> Logger.Metadata {
        var metadata = extra
        if let conversationID {
            metadata["conversationId"] = .string(conversationID.uuidString)
        }
        if let responseID {
            metadata["responseId"] = .string(responseID.uuidString)
        }
        metadata["providerKind"] = .string(descriptor.kind.rawValue)
        metadata["connectionType"] = .string(descriptor.connectionType.rawValue)
        if descriptor.baseURL.isEmpty == false {
            metadata["baseURL"] = .string(descriptor.baseURL)
        }
        return metadata
    }
}

/// Bridges the existing `LLMProvider` API surface into the v2 `LlmCapability`
/// contract.
///
/// The realtime stack is still under construction, so HTTP-bound providers
/// continue to speak through `LLMProvider`. The adapter keeps those
/// implementations usable inside the new session pipeline until bespoke v2
/// capabilities land for every provider.
final actor LegacyLlmCapabilityAdapter: LlmCapability {
    private let descriptor: ProviderDescriptor
    private let provider: any LLMProvider
    private let dateProvider: @Sendable () -> Date
    private let uuidProvider: @Sendable () -> UUID
    private let eventBufferLimit: Int
    private let logger = Logger(label: "Core.LegacyLlmCapabilityAdapter")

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
        let context = LegacyLlmLogMetadataContext(descriptor: descriptor)
        logger.debug(
            "Listing models",
            metadata: context.metadata()
        )
        let models = try await provider.listModels()
        logger.debug(
            "Models received",
            metadata: context.metadata([
                "modelCount": MetadataValue.stringConvertible(models.count)
            ])
        )
        let response = ServerBackedProviderModelListResponseEvent(
            requestID: request.requestID.uuidString,
            models: models.map { ServerBackedProviderModelListResponseEvent.Model(id: $0) }
        )
        emit(.providerModelListResponse(response))
    }

    func performCreateResponse(_ request: LlmInferenceRequest) async throws {
        try Task.checkCancellation()
        let requestContext = LegacyLlmLogMetadataContext(
            descriptor: descriptor,
            conversationID: request.conversationID,
            responseID: request.responseID
        )
        guard responseTasks[request.responseID] == nil else {
            logger.warning(
                "Duplicate createResponse invocation",
                metadata: requestContext.metadata()
            )
            throw ProviderError.operationFailed("Response already in flight for \(request.responseID)")
        }

        logger.info(
            "Starting provider streaming completion",
            metadata: requestContext.metadata([
                "model": MetadataValue.string(request.modelID),
                "promptLength": MetadataValue.stringConvertible(request.prompt.count)
            ])
        )

        let stream = provider.startStreamingCompletion(
            model: request.modelID,
            promptParts: [request.prompt]
        )
        let descriptor = self.descriptor
        let dateProvider = self.dateProvider
        let uuidProvider = self.uuidProvider
        let task = Task<Void, Never> { [weak self, descriptor, dateProvider, uuidProvider, request, requestContext] in
            guard let self else { return }
            self.logger.debug(
                "Emitting responseCreated",
                metadata: requestContext.metadata()
            )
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
            var tokenCount = 0

            do {
                responseLoop: for try await chunk in stream {
                    try Task.checkCancellation()
                    switch chunk {
                    case let .token(token):
                        accumulated.append(token.textChunk)
                        tokenCount += 1
                        self.logger.trace(
                            "Token received",
                            metadata: requestContext.metadata([
                                "tokenIndex": MetadataValue.stringConvertible(tokenCount),
                                "chunkLength": MetadataValue.stringConvertible(token.textChunk.count)
                            ])
                        )
                    case .done:
                        didComplete = true
                        self.logger.debug(
                            "Provider signalled completion",
                            metadata: requestContext.metadata([
                                "tokenCount": MetadataValue.stringConvertible(tokenCount)
                            ])
                        )
                        break responseLoop
                    }
                }

                try Task.checkCancellation()

                if Task.isCancelled {
                    self.logger.debug(
                        "Task cancelled before completion",
                        metadata: requestContext.metadata()
                    )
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
                    self.logger.info(
                        "Message emitted",
                        metadata: requestContext.metadata([
                            "sequence": MetadataValue.stringConvertible(sequence),
                            "tokenCount": MetadataValue.stringConvertible(tokenCount)
                        ])
                    )

                    let completed = ServerBackedLLMResponseCompletedEvent(
                        conversationID: request.conversationID,
                        responseID: request.responseID,
                        updatedAt: now
                    )
                    await self.emit(.responseCompleted(completed))
                    self.logger.info(
                        "Response completed",
                        metadata: requestContext.metadata()
                    )
                }
            } catch is CancellationError {
                let cancelled = ServerBackedLLMResponseCancelledEvent(
                    conversationID: request.conversationID,
                    responseID: request.responseID,
                    updatedAt: dateProvider()
                )
                await self.emit(.responseCancelled(cancelled))
                self.logger.info(
                    "Response cancelled",
                    metadata: requestContext.metadata()
                )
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
                self.logger.error(
                    "Response failed",
                    metadata: requestContext.metadata([
                        "error": MetadataValue.string(String(describing: error))
                    ])
                )
            }

            await self.finishResponse(responseID: request.responseID)
            self.logger.debug(
                "Response task finished",
                metadata: requestContext.metadata()
            )
        }

        responseTasks[request.responseID] = task
        logger.debug(
            "Streaming task registered",
            metadata: requestContext.metadata()
        )
    }

    func performCancelResponse(_ cancellation: LlmResponseCancellation) async throws {
        try Task.checkCancellation()
        let cancellationContext = LegacyLlmLogMetadataContext(
            descriptor: descriptor,
            conversationID: cancellation.conversationID,
            responseID: cancellation.responseID
        )
        guard let task = responseTasks[cancellation.responseID] else {
            logger.debug(
                "No streaming task to cancel",
                metadata: cancellationContext.metadata()
            )
            return
        }
        logger.info(
            "Cancelling streaming task",
            metadata: cancellationContext.metadata()
        )
        task.cancel()
    }

    func install(continuation: AsyncStream<LlmSessionEvent>.Continuation) {
        let context = LegacyLlmLogMetadataContext(descriptor: descriptor)
        if continuationIdentifier != nil {
            continuationIdentifier = nil
            self.continuation?.finish()
            logger.debug("Replacing existing continuation", metadata: context.metadata())
        }

        let identifier = ObjectIdentifier(continuation as AnyObject)
        self.continuation = continuation
        continuationIdentifier = identifier
        continuation.onTermination = { [weak self] _ in
            Task<Void, Never> { [weak self] in
                await self?.handleTermination(for: identifier)
            }
        }

        logger.debug("Continuation installed", metadata: context.metadata())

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
            logger.debug(
                "Flushing pending events",
                metadata: context.metadata([
                    "count": MetadataValue.stringConvertible(events.count)
                ])
            )
            for event in events {
                continuation.yield(event)
            }
        }
    }

    func performTeardown() async {
        let context = LegacyLlmLogMetadataContext(descriptor: descriptor)
        continuation?.finish()
        continuation = nil
        handleTermination()
        logger.debug("Teardown invoked", metadata: context.metadata())
    }

    func emit(_ event: LlmSessionEvent) {
        let context = LegacyLlmLogMetadataContext(descriptor: descriptor)
        if let continuation {
            continuation.yield(event)
            logger.trace(
                "Event emitted",
                metadata: context.metadata([
                    "event": MetadataValue.string(String(describing: event))
                ])
            )
            return
        }

        pendingEvents.append(event)
        logger.trace(
            "Event buffered",
            metadata: context.metadata([
                "event": MetadataValue.string(String(describing: event)),
                "bufferSize": MetadataValue.stringConvertible(pendingEvents.count)
            ])
        )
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
        logger.debug(
            "Cleared response task",
            metadata: LegacyLlmLogMetadataContext(
                descriptor: descriptor,
                responseID: responseID
            ).metadata()
        )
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
        logger.debug(
            "Continuation terminated",
            metadata: LegacyLlmLogMetadataContext(descriptor: descriptor).metadata()
        )
    }
}
