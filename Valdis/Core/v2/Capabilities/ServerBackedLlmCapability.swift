import Foundation
import Logging

private typealias MetadataValue = Logger.MetadataValue

final actor ServerBackedLlmCapability: LlmCapability {
    private struct LogMetadataContext: Sendable {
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

    private struct ResponseCreatePayload: Encodable, Sendable {
        var conversationID: UUID
        var responseID: UUID
        var model: String
        var prompt: String
        var params: LLMParams?
        var createdAt: Date

        enum CodingKeys: String, CodingKey {
            case conversationID = "conversation_id"
            case responseID = "response_id"
            case model
            case prompt
            case params
            case createdAt = "created_at"
        }
    }

    private struct ResponseCancelPayload: Encodable, Sendable {
        var conversationID: UUID
        var responseID: UUID

        enum CodingKeys: String, CodingKey {
            case conversationID = "conversation_id"
            case responseID = "response_id"
        }
    }

    private let descriptor: ProviderDescriptor
    private let transport: any TransportConnection
    private let restConnection: (any RestConnection)?
    private let codec: ServerBackedCodec
    private let keychain: KeychainClient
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
        transportFactory: TransportFactory,
        codec: ServerBackedCodec = ServerBackedCodec(),
        policy: SessionPolicy = SessionPolicy(),
        keychain: KeychainClient = .live,
        dateProvider: @escaping @Sendable () -> Date = Date.init,
        uuidProvider: @escaping @Sendable () -> UUID = UUID.init,
        logger: Logger = Logger(label: "Capabilities.ServerBackedLlmCapability")
    ) throws {
        self.descriptor = descriptor
        self.codec = codec
        self.policy = policy
        self.keychain = keychain
        self.dateProvider = dateProvider
        self.uuidProvider = uuidProvider
        self.logger = logger

        let primaryTransport = try transportFactory.makeTransport(
            storageKind: descriptor.storageKind,
            connectionType: descriptor.connectionType
        )
        transport = primaryTransport

        if let rest = try? transportFactory.makeTransport(
            storageKind: descriptor.storageKind,
            connectionType: .http
        ) as? any RestConnection {
            restConnection = rest
        } else {
            restConnection = nil
        }

        provisioning = ServerBackedModelProvisioning(transport: primaryTransport)

        if let restConnection {
            conversations = ServerBackedConversationsFacet(
                descriptor: descriptor,
                restConnection: restConnection,
                keychain: keychain,
                uuidProvider: uuidProvider,
                logger: logger
            )
        } else {
            conversations = nil
        }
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
        guard let restConnection else {
            throw ProviderError.capabilityUnavailable("REST transport unavailable for model list request")
        }

        var headers = try makeAuthHeaders(contentType: nil)
        headers["Accept"] = "application/json"
        let command = RestCommand(
            identifier: request.requestID,
            path: "/v1/llm/models",
            method: .get,
            headers: headers
        )

        let response = try await restConnection.execute(command)
        guard let response else {
            logger.warning(
                "REST model list returned no event",
                metadata: LogMetadataContext(descriptor: descriptor).metadata()
            )
            return
        }

        emit(LlmSessionEvent(sessionEvent: response))
    }

    func performCreateResponse(_ request: LlmInferenceRequest) async throws {
        try Task.checkCancellation()
        guard let restConnection else {
            throw ProviderError.capabilityUnavailable("REST transport unavailable for response creation")
        }

        let context = LogMetadataContext(
            descriptor: descriptor,
            conversationID: request.conversationID,
            responseID: request.responseID
        )

        guard responseCommands[request.responseID] == nil else {
            logger.warning(
                "Duplicate response creation requested",
                metadata: context.metadata()
            )
            throw ProviderError.operationFailed("Response already pending for \(request.responseID)")
        }

        let commandID = uuidProvider()
        responseCommands[request.responseID] = commandID

        let payload = ResponseCreatePayload(
            conversationID: request.conversationID,
            responseID: request.responseID,
            model: request.modelID,
            prompt: request.prompt,
            params: request.params,
            createdAt: dateProvider()
        )

        let encoder = ServerBackedJSON.makeEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        let body = try encoder.encode(payload)

        var headers = try makeAuthHeaders(contentType: "application/json")
        headers["Accept"] = "application/json"

        let command = RestCommand(
            identifier: commandID,
            path: "/v1/llm/responses",
            method: .post,
            headers: headers,
            body: body
        )

        logger.info(
            "Dispatching response create request",
            metadata: context.metadata([
                "promptLength": MetadataValue.stringConvertible(request.prompt.count)
            ])
        )

        do {
            _ = try await restConnection.execute(command)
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
        guard let restConnection else {
            throw ProviderError.capabilityUnavailable("REST transport unavailable for response cancellation")
        }

        let context = LogMetadataContext(
            descriptor: descriptor,
            conversationID: cancellation.conversationID,
            responseID: cancellation.responseID
        )

        guard let commandID = responseCommands.removeValue(forKey: cancellation.responseID) else {
            logger.warning(
                "Attempted to cancel unknown response",
                metadata: context.metadata()
            )
            return
        }

        transport.cancel(id: .command(commandID))

        let payload = ResponseCancelPayload(
            conversationID: cancellation.conversationID,
            responseID: cancellation.responseID
        )
        let encoder = ServerBackedJSON.makeEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        let body = try encoder.encode(payload)

        var headers = try makeAuthHeaders(contentType: "application/json")
        headers["Accept"] = "application/json"

        let command = RestCommand(
            identifier: uuidProvider(),
            path: "/v1/llm/responses/\(cancellation.responseID.uuidString)",
            method: .delete,
            headers: headers,
            body: body
        )

        logger.info(
            "Dispatching response cancellation",
            metadata: context.metadata()
        )

        _ = try await restConnection.execute(command)
    }
}

private extension ServerBackedLlmCapability {
    func install(continuation: AsyncStream<LlmSessionEvent>.Continuation) {
        if let continuationIdentifier {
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

        case .disconnected, .providerModelListResponse, .messageCreated, .responseCreated:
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

    func makeAuthHeaders(contentType: String?) throws -> [String: String] {
        let resolved = try descriptor.authCredentials.resolved(using: keychain)
        var headers: [String: String] = [:]
        if let header = resolved.authorizationHeader {
            headers[header.name] = header.value
        }
        if let contentType {
            headers["Content-Type"] = contentType
        }
        return headers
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
