import Foundation
import Logging

actor ServerBackedWebSocketConnection: WebSocketConnection {
    nonisolated let policy: SessionPolicy

    nonisolated private let logger: Logger
    private let urlSession: URLSession
    private var task: URLSessionWebSocketTask?
    private var receiveTask: Task<Void, Never>?
    nonisolated private let eventStream: AsyncStream<ServerBackedSessionEvent>
    private var eventContinuation: AsyncStream<ServerBackedSessionEvent>.Continuation?
    nonisolated private let provisioningStream: AsyncStream<ProvisionEvent>
    private var provisioningContinuation: AsyncStream<ProvisionEvent>.Continuation?

    init(
        descriptor: ProviderDescriptor,
        policy: SessionPolicy,
        keychain: KeychainClient,
        urlSession: URLSession = .shared,
        logger: Logger = Logger(label: "Transports.ServerBackedWebSocket")
    ) throws {
        self.policy = policy
        self.logger = logger
        self.urlSession = urlSession

        let eventPair = AsyncStream.makeStream(
            of: ServerBackedSessionEvent.self,
            bufferingPolicy: .bufferingOldest(policy.eventBufferLimit)
        )
        eventStream = eventPair.stream
        eventContinuation = eventPair.continuation

        let provisioningPair = AsyncStream.makeStream(of: ProvisionEvent.self, bufferingPolicy: .unbounded)
        provisioningStream = provisioningPair.stream
        provisioningContinuation = provisioningPair.continuation

        let request = try Self.makeRealtimeRequest(
            descriptor: descriptor,
            keychain: keychain,
            timeout: policy.requestTimeout
        )
        let task = urlSession.webSocketTask(with: request)
        self.task = task
        task.resume()
        eventContinuation?.yield(.connected)

        Task { await self.startReceiving() }
    }

    private func startReceiving() {
        // Ensure we don't leak multiple receivers if init somehow races
        receiveTask?.cancel()
        receiveTask = Task { [weak self] in
            guard let self else { return }
            await self.pumpMessages()
        }
    }

    deinit {
        receiveTask?.cancel()
        task?.cancel(with: .goingAway, reason: nil)
        eventContinuation?.finish()
        provisioningContinuation?.finish()
    }

    func send(_ command: TransportCommand) async throws {
        logCommand(command)

        switch command.payload {
        case .envelope(let event):
            do {
                let envelope = try makeOutboundEnvelope(from: event)
                logOutbound(envelope)
                let data = try encodeEnvelope(envelope)
                if let string = String(data: data, encoding: .utf8) {
                    try await task?.send(.string(string))
                } else {
                    try await task?.send(.data(data))
                }
            } catch {
                throw TransportError.codecFailure(error)
            }
        case .rest:
            throw TransportError.invalidCommandContext(expected: "envelope")
        }
    }

    nonisolated func events() -> AsyncStream<ServerBackedSessionEvent> {
        eventStream
    }

    nonisolated func provisioningEvents() -> AsyncStream<ProvisionEvent> {
        provisioningStream
    }

    nonisolated func cancel(id: TransportCancellation) {
        logger.debug("Transport cancellation requested", metadata: ["id": .string(String(describing: id))])
    }
}

private extension ServerBackedWebSocketConnection {
    func pumpMessages() async {
        guard let task else { return }

        while Task.isCancelled == false {
            do {
                let message = try await task.receive()
                await handle(message: message)
            } catch {
                await handleFailure(error)
                break
            }
        }

        eventContinuation?.finish()
        provisioningContinuation?.finish()
    }

    func handle(message: URLSessionWebSocketTask.Message) async {
        let payload: Data?
        switch message {
        case .data(let data):
            payload = data
        case .string(let string):
            payload = string.data(using: .utf8)
        @unknown default:
            payload = nil
        }

        guard let payload else { return }

        do {
            let realtimeEvent = try RealtimeEventCodec.decode(payload)
            let serverEvent = ServerBackedEvent(realtimeEvent: realtimeEvent)
            logInbound(serverEvent, realtimeEvent: realtimeEvent)
            eventContinuation?.yield(.message(serverEvent))
        } catch {
            logger.error(
                "Failed to decode realtime payload",
                metadata: ["reason": .string(String(describing: error))]
            )
            let failure = ServerBackedSessionFailure(
                error: ServerBackedErrorEvent(
                    message: "Failed to decode realtime payload",
                    details: ["reason": error.localizedDescription]
                )
            )
            eventContinuation?.yield(.failure(failure))
        }
    }

    func handleFailure(_ error: Error) async {
        logger.error("WebSocket receive failed", metadata: ["error": .string(String(describing: error))])
        let disconnection = ServerBackedSessionDisconnection(
            reason: error.localizedDescription,
            willRetry: false
        )
        eventContinuation?.yield(.disconnected(disconnection))
    }

    static func makeRealtimeRequest(
        descriptor: ProviderDescriptor,
        keychain: KeychainClient,
        timeout: Duration
    ) throws -> URLRequest {
        guard let endpoint = ServerBackedEndpoint(rawValue: descriptor.baseURL) else {
            throw ProviderError.capabilityUnavailable("Invalid base URL for WebSocket transport")
        }

        guard let url = endpoint.appendingRealtimePath("/api/v1/realtime") else {
            throw ProviderError.capabilityUnavailable("Failed to build realtime endpoint URL")
        }

        var request = URLRequest(url: url)
        if timeout != .zero {
            request.timeoutInterval = timeout.timeInterval
        }
        let resolved = try descriptor.authCredentials.resolved(using: keychain)
        if let header = resolved.authorizationHeader {
            request.setValue(header.value, forHTTPHeaderField: header.name)
        }

        return request
    }
}

private extension Duration {
    var timeInterval: TimeInterval {
        let components = self.components
        let seconds = Double(components.seconds)
        let attoseconds = Double(components.attoseconds)
        return seconds + attoseconds / 1_000_000_000_000_000_000
    }
}

private extension ServerBackedWebSocketConnection {
    func makeOutboundEnvelope(from event: ServerBackedEvent) throws -> RealtimeEventEnvelope {
        switch event {
        case .command(let envelope):
            return envelope
        default:
            let realtimeEvent = try makeRealtimeEvent(from: event)
            return try RealtimeEventEnvelope(realtimeEvent)
        }
    }

    func encodeEnvelope(_ envelope: RealtimeEventEnvelope) throws -> Data {
        let payloadObject = try JSONSerialization.jsonObject(with: envelope.payload)
        let object: [String: Any] = [
            "type": envelope.type.rawValue,
            "payload": payloadObject
        ]
        return try JSONSerialization.data(withJSONObject: object)
    }

    func makeRealtimeEvent(from event: ServerBackedEvent) throws -> any RealtimeEvent {
        switch event {
        case let .error(payload):
            return ErrorEvent(error: payload)

        case .conversationCreated,
             .conversationUpdated,
             .conversationDeleted:
            throw RealtimeEnvelopeEncodingError.unsupportedOutboundEvent(String(describing: event))

        case let .providerTagsResponse(response):
            return response

        case let .llm(llmEvent):
            return try makeRealtimeEvent(from: llmEvent)

        case let .command(envelope):
            return try makeRealtimeCommand(from: envelope)

        case let .unknown(unknown):
            throw RealtimeEnvelopeEncodingError.unsupportedOutboundEvent(unknown.kind)
        }
    }

    func makeRealtimeEvent(from event: ServerBackedLLMEvent) throws -> any RealtimeEvent {
        switch event {
        case let .messageCreated(payload):
            return payload
        case let .responseCreated(payload):
            return payload
        case let .responseCompleted(payload):
            return payload
        case let .responseFailed(payload):
            return payload
        case let .responseCancelled(payload):
            return payload
        }
    }

    func makeRealtimeCommand(from envelope: RealtimeEventEnvelope) throws -> any RealtimeEvent {
        switch envelope.type {
        case .conversationCreate:
            return try ConversationCreateEvent.fromJSON(envelope.payload)
        case .conversationItemsCreate:
            return try ConversationItemsCreateEvent.fromJSON(envelope.payload)
        case .conversationHistoryRequest:
            return try ConversationHistoryRequestEvent.fromJSON(envelope.payload)
        case .conversationSubscribe:
            return try ConversationSubscribeEvent.fromJSON(envelope.payload)
        case .conversationListRequest:
            return try ConversationListRequestEvent.fromJSON(envelope.payload)
        case .conversationRenameRequest:
            return try ConversationRenameRequestEvent.fromJSON(envelope.payload)
        case .conversationDeleteRequest:
            return try ConversationDeleteRequestEvent.fromJSON(envelope.payload)
        case .providerProbeRequest:
            return try ProviderProbeRequestEvent.fromJSON(envelope.payload)
        case .providerTagsRequest:
            return try ProviderTagsRequestEvent.fromJSON(envelope.payload)
        default:
            throw RealtimeEnvelopeEncodingError.unsupportedCommandType(envelope.type.rawValue)
        }
    }

    func logCommand(_ command: TransportCommand) {
        var metadata: Logger.Metadata = [
            "commandId": .string(command.id.uuidString)
        ]

        switch command.payload {
        case let .envelope(event):
            var merged = metadata
            self.metadata(for: event).forEach { merged[$0.key] = $0.value }
            metadata = merged
            logger.info("Sending websocket command", metadata: metadata)
        case let .rest(rest):
            metadata["restPath"] = .string(rest.path)
            metadata["restMethod"] = .string(rest.method.rawValue.uppercased())
            metadata["restCommandId"] = .string(rest.identifier.uuidString)
            logger.info("Sending REST command", metadata: metadata)
        }
    }

    func logOutbound(_ envelope: RealtimeEventEnvelope) {
        if let string = String(data: envelope.payload, encoding: .utf8) {
            logger.info("WebSocket outbound [\(envelope.type.rawValue)]: \(string)")
        } else {
            logger.info(
                "WebSocket outbound [\(envelope.type.rawValue)] (non-UTF8)",
                metadata: [
                    "payloadBase64": .string(envelope.payload.base64EncodedString()),
                    "length": .string(String(envelope.payload.count))
                ]
            )
        }
    }

    func logInbound(_ event: ServerBackedEvent, realtimeEvent: any RealtimeEvent) {
        if let envelope = try? RealtimeEventEnvelope(realtimeEvent) {
            logInbound(envelope)
        } else if case let .unknown(unknown) = event {
            logInboundUnknown(kind: unknown.kind, payload: unknown.payload)
        }

        logger.info("Received websocket event", metadata: self.metadata(for: event))
    }

    func logInbound(_ envelope: RealtimeEventEnvelope) {
        if let string = String(data: envelope.payload, encoding: .utf8) {
            logger.info("WebSocket inbound [\(envelope.type.rawValue)]: \(string)")
        } else {
            logger.info(
                "WebSocket inbound [\(envelope.type.rawValue)] (non-UTF8)",
                metadata: [
                    "payloadBase64": .string(envelope.payload.base64EncodedString()),
                    "length": .string(String(envelope.payload.count))
                ]
            )
        }
    }

    func logInboundUnknown(kind: String, payload: Data) {
        if let string = String(data: payload, encoding: .utf8) {
            logger.info("WebSocket inbound [\(kind)]: \(string)")
        } else {
            logger.info(
                "WebSocket inbound [\(kind)] (non-UTF8)",
                metadata: [
                    "payloadBase64": .string(payload.base64EncodedString()),
                    "length": .string(String(payload.count))
                ]
            )
        }
    }

    func metadata(for event: ServerBackedEvent) -> Logger.Metadata {
        switch event {
        case let .error(error):
            return [
                "eventKind": .string("error"),
                "message": .string(error.message)
            ]
        case let .conversationCreated(created):
            return [
                "eventKind": .string("conversation.created"),
                "conversationId": .string(created.conversationID.uuidString)
            ]
        case let .conversationUpdated(updated):
            return [
                "eventKind": .string("conversation.updated"),
                "conversationId": .string(updated.conversationID.uuidString)
            ]
        case let .conversationDeleted(deleted):
            return [
                "eventKind": .string("conversation.deleted"),
                "conversationId": .string(deleted.conversationID.uuidString)
            ]
        case let .providerTagsResponse(response):
            return [
                "eventKind": .string("provider.tags.response"),
                "requestId": .string(response.requestID)
            ]
        case let .command(envelope):
            return [
                "eventKind": .string(envelope.type.rawValue)
            ]
        case let .llm(llmEvent):
            return metadata(for: llmEvent)
        case let .unknown(unknown):
            return [
                "eventKind": .string(unknown.kind)
            ]
        }
    }

    func metadata(for event: ServerBackedLLMEvent) -> Logger.Metadata {
        switch event {
        case let .messageCreated(message):
            return [
                "eventKind": .string("llm.message.created"),
                "conversationId": .string(message.conversationID.uuidString),
                "messageId": .string(message.messageID.uuidString)
            ]
        case let .responseCreated(response):
            return [
                "eventKind": .string("llm.response.created"),
                "conversationId": .string(response.conversationID.uuidString),
                "responseId": .string(response.responseID.uuidString),
                "model": .string(response.model)
            ]
        case let .responseCompleted(response):
            return [
                "eventKind": .string("llm.response.completed"),
                "conversationId": .string(response.conversationID.uuidString),
                "responseId": .string(response.responseID.uuidString)
            ]
        case let .responseFailed(response):
            return [
                "eventKind": .string("llm.response.failed"),
                "conversationId": .string(response.conversationID.uuidString),
                "responseId": .string(response.responseID.uuidString),
                "error": .string(response.error.message)
            ]
        case let .responseCancelled(response):
            return [
                "eventKind": .string("llm.response.cancelled"),
                "conversationId": .string(response.conversationID.uuidString),
                "responseId": .string(response.responseID.uuidString)
            ]
        }
    }
}

private enum RealtimeEnvelopeEncodingError: Error, LocalizedError {
    case unsupportedOutboundEvent(String)
    case unsupportedCommandType(String)

    var errorDescription: String? {
        switch self {
        case .unsupportedOutboundEvent(let kind):
            return "Unsupported outbound realtime event: \(kind)"
        case .unsupportedCommandType(let type):
            return "Unsupported realtime command type: \(type)"
        }
    }
}

private extension ServerBackedEvent {
    init(realtimeEvent: any RealtimeEvent) {
        let type = type(of: realtimeEvent).eventType

        switch type {
        case .error:
            if let event = realtimeEvent as? ErrorEvent {
                self = .error(event.error)
                return
            }

        case .conversationCreated:
            if let event = realtimeEvent as? ConversationCreatedEvent {
                self = .conversationCreated(event)
                return
            }

        case .conversationUpdated:
            if let event = realtimeEvent as? ConversationUpdatedEvent {
                self = .conversationUpdated(event)
                return
            }

        case .conversationDeleted:
            if let event = realtimeEvent as? ConversationDeletedEvent {
                self = .conversationDeleted(event)
                return
            }

        case .providerTagsResponse:
            if let event = realtimeEvent as? ProviderTagsResponseEvent {
                self = .providerTagsResponse(event)
                return
            }

        case .conversationItemAdded:
            if let event = realtimeEvent as? ConversationItemAddedEvent {
                self = .llm(.messageCreated(event))
                return
            }

        case .conversationResponseCreated:
            if let event = realtimeEvent as? ConversationResponseCreatedEvent {
                self = .llm(.responseCreated(event))
                return
            }

        case .conversationResponseCompleted:
            if let event = realtimeEvent as? ConversationResponseCompletedEvent {
                self = .llm(.responseCompleted(event))
                return
            }

        case .conversationResponseFailed:
            if let event = realtimeEvent as? ConversationResponseFailedEvent {
                self = .llm(.responseFailed(event))
                return
            }

        case .conversationResponseCancelled:
            if let event = realtimeEvent as? ConversationResponseCancelledEvent {
                self = .llm(.responseCancelled(event))
                return
            }

        default:
            break
        }

        let payload = (try? realtimeEvent.toJSON()) ?? Data()
        self = .unknown(ServerBackedUnknownEvent(kind: type.rawValue, payload: payload))
    }
}
