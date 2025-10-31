import Foundation
import Logging

private typealias MetadataValue = Logger.MetadataValue

private extension ServerBackedEvent {
    static func providerTagsRequest(_ request: LlmModelListRequest) -> Self {
        let payload = ProviderTagsRequestPayload(
            requestID: request.requestID.uuidString
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601

        do {
            let data = try encoder.encode(payload)
            return .unknown(ServerBackedUnknownEvent(kind: "provider.tags.request", payload: data))
        } catch {
            assertionFailure("Failed to encode provider.tags.request payload: \(error)")
            return .unknown(ServerBackedUnknownEvent(kind: "provider.tags.request", payload: Data()))
        }
    }
}

private struct ProviderTagsRequestPayload: Codable {
    var requestID: String

    enum CodingKeys: String, CodingKey {
        case requestID = "request_id"
    }
}

final actor ServerBackedLlmCapability: LlmCapability {
    private struct LogMetadataContext: Sendable {
        let descriptor: ProviderDescriptor
        let conversationID: UUID?
        let responseID: UUID?
        let commandID: UUID?

        init(
            descriptor: ProviderDescriptor,
            conversationID: UUID? = nil,
            responseID: UUID? = nil,
            commandID: UUID? = nil
        ) {
            self.descriptor = descriptor
            self.conversationID = conversationID
            self.responseID = responseID
            self.commandID = commandID
        }

        func metadata(_ extra: Logger.Metadata = [:]) -> Logger.Metadata {
            var metadata = extra
            if let conversationID {
                metadata["conversationId"] = .string(conversationID.uuidString)
            }
            if let responseID {
                metadata["responseId"] = .string(responseID.uuidString)
            }
            if let commandID {
                metadata["commandId"] = .string(commandID.uuidString)
            }
            metadata["providerKind"] = .string(descriptor.kind.rawValue)
            metadata["connectionType"] = .string(descriptor.connectionType.rawValue)
            if descriptor.baseURL.isEmpty == false {
                metadata["baseURL"] = .string(descriptor.baseURL)
            }
            return metadata
        }
    }

    private struct ResponseCreatePayload: Encodable, Sendable {
        var commandID: UUID
        var conversationID: UUID
        var responseID: UUID
        var model: String
        var prompt: String
        var params: LLMParams?
        var createdAt: Date

        enum CodingKeys: String, CodingKey {
            case commandID = "command_id"
            case conversationID = "conversation_id"
            case responseID = "response_id"
            case model
            case prompt
            case params
            case createdAt = "created_at"
        }
    }

    private struct ResponseCancelPayload: Encodable, Sendable {
        var commandID: UUID
        var conversationID: UUID
        var responseID: UUID

        enum CodingKeys: String, CodingKey {
            case commandID = "command_id"
            case conversationID = "conversation_id"
            case responseID = "response_id"
        }
    }

    private let descriptor: ProviderDescriptor
    private let transport: any TransportConnection
    private let codec: ServerBackedCodec
    private let policy: SessionPolicy
    private let dateProvider: @Sendable () -> Date
    private let uuidProvider: @Sendable () -> UUID
    private let logger: Logger
    private let provisioning: ModelProvisioning?
    private let conversations: LlmConversationsFacet?

    private var continuation: AsyncStream<LlmSessionEvent>.Continuation?
    private var continuationIdentifier: ObjectIdentifier?
    private var pendingEvents: [LlmSessionEvent] = []
    private var hasEmittedConnected = false
    private var responseCommands: [UUID: UUID] = [:]
    private var eventTask: Task<Void, Never>?
    private var isFinished = false

    init(
        descriptor: ProviderDescriptor,
        transport: any TransportConnection,
        codec: ServerBackedCodec = ServerBackedCodec(),
        policy: SessionPolicy = SessionPolicy(),
        dateProvider: @escaping @Sendable () -> Date = Date.init,
        uuidProvider: @escaping @Sendable () -> UUID = UUID.init,
        logger: Logger = Logger(label: "Capabilities.ServerBackedLlmCapability")
    ) throws {
        self.descriptor = descriptor
        self.codec = codec
        self.policy = policy
        self.dateProvider = dateProvider
        self.uuidProvider = uuidProvider
        self.logger = logger

        self.transport = transport

        provisioning = ServerBackedModelProvisioning(transport: transport)
        conversations = ServerBackedConversationsFacet(
            descriptor: descriptor,
            transport: transport,
            uuidProvider: uuidProvider,
            logger: logger
        )
    }

    deinit {
        eventTask?.cancel()
    }

    nonisolated var modelProvisioning: ModelProvisioning? { provisioning }
    nonisolated var conversationsFacet: LlmConversationsFacet? { conversations }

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
            bufferingPolicy: .bufferingOldest(policy.eventBufferLimit)
        ) { continuation in
            Task<Void, Never> { [weak self, continuation] in
                await self?.install(continuation: continuation)
            }
        }
    }
}

private extension ServerBackedLlmCapability {
    func performListModels(_ request: LlmModelListRequest) async throws {
        try Task.checkCancellation()

        let commandID = request.requestID
        let context = LogMetadataContext(descriptor: descriptor, commandID: commandID)

        logger.info(
            "Dispatching provider tags request",
            metadata: context.metadata()
        )

        let event = ServerBackedEvent.providerTagsRequest(request)
        try await sendCommand(
            id: commandID,
            kind: "provider.tags.request",
            event: event,
            context: context
        )
    }

    func performCreateResponse(_ request: LlmInferenceRequest) async throws {
        try Task.checkCancellation()

        let commandID = uuidProvider()
        let context = LogMetadataContext(
            descriptor: descriptor,
            conversationID: request.conversationID,
            responseID: request.responseID,
            commandID: commandID
        )

        guard responseCommands[request.responseID] == nil else {
            logger.warning(
                "Duplicate response creation requested",
                metadata: context.metadata()
            )
            throw ProviderError.operationFailed("Response already pending for \(request.responseID)")
        }

        responseCommands[request.responseID] = commandID

        let payload = ResponseCreatePayload(
            commandID: commandID,
            conversationID: request.conversationID,
            responseID: request.responseID,
            model: request.modelID,
            prompt: request.prompt,
            params: request.params,
            createdAt: dateProvider()
        )

        logger.info(
            "Dispatching response create request",
            metadata: context.metadata([
                "promptLength": MetadataValue.stringConvertible(request.prompt.count)
            ])
        )

        do {
            try await sendCommand(
                id: commandID,
                kind: "provider.response.create",
                payload: payload,
                context: context
            )
        } catch {
            responseCommands.removeValue(forKey: request.responseID)
            throw error
        }

        emitConnectedIfNeeded()

        let createdEvent = ServerBackedLLMResponseCreatedEvent(
            conversationID: request.conversationID,
            responseID: request.responseID,
            createdAt: payload.createdAt,
            model: request.modelID
        )
        _ = try? codec.makeEnvelope(from: .llm(.responseCreated(createdEvent)))
        emit(.responseCreated(createdEvent))
    }

    func performCancelResponse(_ cancellation: LlmResponseCancellation) async throws {
        try Task.checkCancellation()

        let cancellationCommandID = uuidProvider()
        let context = LogMetadataContext(
            descriptor: descriptor,
            conversationID: cancellation.conversationID,
            responseID: cancellation.responseID,
            commandID: cancellationCommandID
        )

        let trackedCommandID = responseCommands.removeValue(forKey: cancellation.responseID)
        if let trackedCommandID {
            transport.cancel(id: .command(trackedCommandID))
        } else {
            logger.warning(
                "Attempted to cancel unknown response",
                metadata: context.metadata()
            )
        }

        let payload = ResponseCancelPayload(
            commandID: cancellationCommandID,
            conversationID: cancellation.conversationID,
            responseID: cancellation.responseID
        )
        logger.info(
            "Dispatching response cancellation",
            metadata: context.metadata()
        )

        try await sendCommand(
            id: cancellationCommandID,
            kind: "provider.response.cancel",
            payload: payload,
            context: context
        )
    }
}

private extension ServerBackedLlmCapability {
    func install(continuation: AsyncStream<LlmSessionEvent>.Continuation) {
        if let _ = continuationIdentifier {
            self.continuation?.finish()
            logger.debug(
                "Replacing existing continuation",
                metadata: LogMetadataContext(descriptor: descriptor).metadata()
            )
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
            continuation.yield(.connected)
            hasEmittedConnected = true
        }

        if pendingEvents.isEmpty == false {
            let events = pendingEvents
            pendingEvents.removeAll(keepingCapacity: true)
            for event in events {
                continuation.yield(event)
            }
        }

        startEventsIfNeeded()
    }

    func startEventsIfNeeded() {
        guard eventTask == nil else { return }
        let sessionTransport = transport
        eventTask = Task<Void, Never> { [weak self, sessionTransport] in
            let events = sessionTransport.events()
            for await event in events {
                await self?.handle(sessionEvent: event)
            }
            await self?.finishStream()
        }
    }

    func handle(sessionEvent: ServerBackedSessionEvent) async {
        guard isFinished == false else { return }

        let mapped = LlmSessionEvent(sessionEvent: sessionEvent)
        switch mapped {
        case .connected:
            hasEmittedConnected = true
            emit(.connected)

        case .disconnected, .providerTagsResponse, .conversationItemAdded, .responseCreated:
            emit(mapped)

        case .responseCompleted(let event):
            responseCommands.removeValue(forKey: event.responseID)
            emit(mapped)

        case .responseFailed(let event):
            responseCommands.removeValue(forKey: event.responseID)
            emit(mapped)

        case .responseCancelled(let event):
            responseCommands.removeValue(forKey: event.responseID)
            emit(mapped)

        case .error:
            emit(mapped)
            await finishStream(alreadyFailed: true)

        case .unknown:
            emit(mapped)
        }
    }

    func emit(_ event: LlmSessionEvent) {
        guard isFinished == false else { return }
        if let continuation {
            continuation.yield(event)
            return
        }

        pendingEvents.append(event)
        if pendingEvents.count > policy.eventBufferLimit {
            pendingEvents.removeFirst(pendingEvents.count - policy.eventBufferLimit)
        }
    }

    func emitConnectedIfNeeded() {
        if hasEmittedConnected == false {
            emit(.connected)
            hasEmittedConnected = true
        }
    }

    private func sendCommand(
        id: UUID,
        kind: String,
        payload: some Encodable,
        context: LogMetadataContext
    ) async throws {
        let encoder = ServerBackedJSON.makeEncoder()
        let data = try encoder.encode(payload)
        let event = ServerBackedEvent.unknown(
            ServerBackedUnknownEvent(kind: kind, payload: data)
        )
        try await sendCommand(id: id, kind: kind, event: event, context: context)
    }

    private func sendCommand(
        id: UUID,
        kind: String,
        event: ServerBackedEvent,
        context: LogMetadataContext
    ) async throws {
        let command = TransportCommand(id: id, payload: .envelope(event))
        do {
            try await transport.send(command)
        } catch {
            logger.error(
                "Failed to dispatch server-backed command",
                metadata: context.metadata([
                    "commandKind": .string(kind),
                    "error": .string(String(describing: error))
                ])
            )
            throw error
        }
    }

    func handleTermination(for identifier: ObjectIdentifier) {
        guard identifier == continuationIdentifier else { return }
        continuation = nil
        continuationIdentifier = nil
        pendingEvents.removeAll(keepingCapacity: true)
    }

    func finishStream(alreadyFailed: Bool = false) async {
        guard isFinished == false else { return }
        isFinished = true

        let continuation = self.continuation
        self.continuation = nil
        continuationIdentifier = nil
        pendingEvents.removeAll(keepingCapacity: true)

        if alreadyFailed == false {
            continuation?.finish()
        } else {
            continuation?.finish()
        }

        eventTask?.cancel()
        eventTask = nil
    }
}

private struct ServerBackedModelProvisioning: ModelProvisioning {
    private let transport: any TransportConnection

    init(transport: any TransportConnection) {
        self.transport = transport
    }

    func downloadModel(_ request: ModelProvisioningRequest) -> AsyncStream<ProvisionEvent> {
        _ = request
        return transport.provisioningEvents()
    }

    func ensureModelAvailable(_ request: ModelProvisioningRequest) -> AsyncStream<ProvisionEvent> {
        _ = request
        return transport.provisioningEvents()
    }

    func pullModel(_ request: ModelProvisioningRequest) -> AsyncStream<ProvisionEvent> {
        _ = request
        return transport.provisioningEvents()
    }
}
