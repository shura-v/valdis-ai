import Foundation
import Logging

actor ServerBackedWebSocketConnection: WebSocketConnection {
    nonisolated let policy: SessionPolicy

    nonisolated private let logger: Logger
    private let urlSession: URLSession
    private let snapshot: ProviderSnapshot
    private let keychain: KeychainClient
    private var task: URLSessionWebSocketTask?
    nonisolated private let eventStream: AsyncStream<RealtimeSessionEvent>
    private var eventContinuation: AsyncStream<RealtimeSessionEvent>.Continuation?
    nonisolated private let provisioningStream: AsyncStream<ProvisionEvent>
    private var provisioningContinuation: AsyncStream<ProvisionEvent>.Continuation?
    private var connectionLoopTask: Task<Void, Never>?
    private var shouldReconnect = true

    init(
        snapshot: ProviderSnapshot,
        policy: SessionPolicy,
        keychain: KeychainClient,
        urlSession: URLSession = .shared,
        logger: Logger = Logger(label: "Transports.ServerBackedWebSocket")
    ) throws {
        self.policy = policy
        self.logger = logger
        self.urlSession = urlSession
        self.snapshot = snapshot
        self.keychain = keychain

        let eventPair = AsyncStream.makeStream(
            of: RealtimeSessionEvent.self,
            bufferingPolicy: .bufferingOldest(policy.eventBufferLimit)
        )
        eventStream = eventPair.stream
        eventContinuation = eventPair.continuation

        let provisioningPair = AsyncStream.makeStream(of: ProvisionEvent.self, bufferingPolicy: .unbounded)
        provisioningStream = provisioningPair.stream
        provisioningContinuation = provisioningPair.continuation

        // Validate snapshot upfront so initialiser can throw early.
        _ = try Self.makeRealtimeRequest(
            snapshot: snapshot,
            keychain: keychain,
            timeout: policy.requestTimeout
        )

        Task {
            await startConnectionLoop()
        }
    }

    func startConnectionLoop() async {
        connectionLoopTask = Task { await self.connectionLoop() }
    }

    deinit {
        shouldReconnect = false
        connectionLoopTask?.cancel()
        task?.cancel(with: .goingAway, reason: nil)
        eventContinuation?.finish()
        provisioningContinuation?.finish()
    }

    func send(_ command: TransportCommand) async throws {
        logCommand(command)

        guard let task else {
            throw TransportError.localFailure("WebSocket connection is not established")
        }

        switch command.payload {
        case .realtime(let envelope):
            do {
                logOutbound(envelope)
                let data = try encodeEnvelope(envelope)
                if let string = String(data: data, encoding: .utf8) {
                    try await task.send(.string(string))
                } else {
                    try await task.send(.data(data))
                }
            } catch {
                throw TransportError.codecFailure(String(describing: error))
            }
        case .rest:
            throw TransportError.invalidCommandContext(expected: "realtime")
        }
    }

    nonisolated func events() -> AsyncStream<RealtimeSessionEvent> {
        eventStream
    }

    nonisolated func provisioningEvents() -> AsyncStream<ProvisionEvent> {
        provisioningStream
    }

    nonisolated func cancel(id: TransportCancellation) {
        logger.debug("Transport cancellation requested", metadata: ["id": .string(String(describing: id))])
    }

    func shutdown() async {
        shouldReconnect = false
        connectionLoopTask?.cancel()
        await cleanupConnection()
        task?.cancel(with: .goingAway, reason: nil)
        task = nil
        eventContinuation?.finish()
        provisioningContinuation?.finish()
    }

    func metadataForOutbound(_ envelope: RealtimeEventEnvelope) -> Logger.Metadata {
        switch envelope.type {
        case .historySyncRequest:
            if let payload = envelope.decode(HistorySyncRequestEvent.self) {
                return [
                    "eventKind": .string("history.sync.request"),
                    "requestId": .string(payload.request_id.uuidString),
                    "conversationId": .string(payload.conversation_id.uuidString),
                    "outboundMessageCount": .string(String(payload.messages.count)),
                    "includesConversationSnapshot": .stringConvertible(payload.conversation != nil)
                ]
            }

        case .conversationListRequest:
            if let payload = envelope.decode(ConversationListRequestEvent.self) {
                return [
                    "eventKind": .string("conversation.list.request"),
                    "requestId": .string(payload.request_id.uuidString)
                ]
            }

        case .conversationHistoryRequest:
            if let payload = envelope.decode(ConversationHistoryRequestEvent.self) {
                var metadata: Logger.Metadata = [
                    "eventKind": .string("conversation.history.request"),
                    "requestId": .string(payload.request_id.uuidString),
                    "conversationId": .string(payload.conversation_id.uuidString)
                ]
                if let sinceSeq = payload.since_seq {
                    metadata["sinceSeq"] = .stringConvertible(sinceSeq)
                }
                return metadata
            }

        default:
            break
        }

        return [
            "eventKind": .string(envelope.type.rawValue)
        ]
    }
}

private extension ServerBackedWebSocketConnection {
    func connectionLoop() async {
        while shouldReconnect && Task.isCancelled == false {
            do {
                try await openConnection()
                try await readLoop()
                await cleanupConnection()
                return
            } catch {
                let isCancellation = error is CancellationError

                if isCancellation, (Task.isCancelled || shouldReconnect == false) {
                    await cleanupConnection()
                    return
                }

                await handleFailure(error, willRetry: shouldReconnect)
                await cleanupConnection()

                guard shouldReconnect, Task.isCancelled == false else { return }

                let delay = policy.reconnectDelay
                let delaySeconds = delay.timeInterval
                logger.info(
                    "WebSocket reconnect scheduled",
                    metadata: [
                        "baseURL": .string(snapshot.baseURL),
                        "delaySeconds": .string(String(format: "%.3f", delaySeconds))
                    ]
                )

                if delay > .zero {
                    do {
                        try await Task.sleep(for: delay)
                    } catch {
                        return
                    }
                }

                logger.info(
                    "WebSocket reconnecting",
                    metadata: ["baseURL": .string(snapshot.baseURL)]
                )
            }
        }

        if shouldReconnect == false || Task.isCancelled {
            eventContinuation?.finish()
            provisioningContinuation?.finish()
        }
    }

    func openConnection() async throws {
        let request = try Self.makeRealtimeRequest(
            snapshot: snapshot,
            keychain: keychain,
            timeout: policy.requestTimeout
        )

        let task = urlSession.webSocketTask(with: request)
        self.task = task
        task.resume()
        logger.info(
            "WebSocket connection opened",
            metadata: ["baseURL": .string(snapshot.baseURL)]
        )
        eventContinuation?.yield(.connected)
    }

    func readLoop() async throws {
        guard let task else {
            throw TransportError.localFailure("WebSocket connection is not established")
        }

        while shouldReconnect && Task.isCancelled == false {
            do {
                let message = try await task.receive()
                await handle(message: message)
            } catch {
                throw error
            }
        }
    }

    func cleanupConnection() async {
        task?.cancel(with: .goingAway, reason: nil)
        task = nil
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
            let envelope = try RealtimeEventEnvelope(realtimeEvent)
            logInbound(envelope)
            eventContinuation?.yield(.message(envelope))
        } catch {
            logger.error(
                "Failed to decode realtime payload",
                metadata: ["reason": .string(String(describing: error))]
            )
            let failure = RealtimeSessionFailure(
                error: RealtimeErrorPayload(
                    message: "Failed to decode realtime payload",
                    details: ["reason": error.localizedDescription]
                )
            )
            eventContinuation?.yield(.failure(failure))
        }
    }

    func handleFailure(_ error: Error, willRetry: Bool) async {
        logger.error("WebSocket receive failed", metadata: ["error": .string(String(describing: error))])
        let disconnection = RealtimeSessionDisconnection(
            reason: error.localizedDescription,
            willRetry: willRetry
        )
        eventContinuation?.yield(.disconnected(disconnection))
    }

    static func makeRealtimeRequest(
        snapshot: ProviderSnapshot,
        keychain: KeychainClient,
        timeout: Duration
    ) throws -> URLRequest {
        guard let endpoint = ServerBackedEndpoint(rawValue: snapshot.baseURL) else {
            throw ProviderError.capabilityUnavailable("Invalid base URL for WebSocket transport")
        }

        guard let url = endpoint.appendingRealtimePath("/api/v1/realtime") else {
            throw ProviderError.capabilityUnavailable("Failed to build realtime endpoint URL")
        }

        var request = URLRequest(url: url)
        if timeout != .zero {
            request.timeoutInterval = timeout.timeInterval
        }
        let resolved = try snapshot.authCredentials.resolved(using: keychain)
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
    func encodeEnvelope(_ envelope: RealtimeEventEnvelope) throws -> Data {
        let payloadObject = try JSONSerialization.jsonObject(with: envelope.payload)
        let object: [String: Any] = [
            "type": envelope.type.rawValue,
            "payload": payloadObject
        ]
        return try JSONSerialization.data(withJSONObject: object)
    }

    func logCommand(_ command: TransportCommand) {
        var commandMetadata: Logger.Metadata = [
            "commandId": .string(command.id.uuidString)
        ]

        switch command.payload {
        case let .realtime(envelope):
            commandMetadata.merge(metadata(for: envelope)) { _, new in new }
            logger.info("Sending websocket command", metadata: commandMetadata)
        case let .rest(rest):
            commandMetadata["restPath"] = .string(rest.path)
            commandMetadata["restMethod"] = .string(rest.method.rawValue.uppercased())
            commandMetadata["restCommandId"] = .string(rest.identifier.uuidString)
            logger.info("Sending REST command", metadata: commandMetadata)
        }
    }

    func metadata(for envelope: RealtimeEventEnvelope) -> Logger.Metadata {
        var metadata: Logger.Metadata = [
            "eventKind": .string(envelope.type.rawValue)
        ]

        switch envelope.type {
        case .conversationItemsCreate:
            if let payload = envelope.decode(ConversationItemsCreateEvent.self) {
                metadata["conversationId"] = .string(payload.conversation_id.uuidString)
                metadata["itemsCount"] = .string(String(payload.items.count))
                metadata["requestId"] = .string(payload.request_id.uuidString)
            }

        case .conversationResponseCreate:
            if let payload = envelope.decode(ConversationResponseCreateEvent.self) {
                metadata["conversationId"] = .string(payload.conversation_id.uuidString)
                metadata["responseId"] = .string(payload.response_id.uuidString)
                if let replyTo = payload.reply_to {
                    metadata["replyTo"] = .string(replyTo.uuidString)
                }
                metadata["model"] = .string(payload.model)
                metadata["requestId"] = .string(payload.request_id.uuidString)
            }

        case .conversationRenameRequest:
            if let payload = envelope.decode(ConversationRenameRequestEvent.self) {
                metadata["conversationId"] = .string(payload.conversation_id.uuidString)
            }

        case .conversationDeleteRequest:
            if let payload = envelope.decode(ConversationDeleteRequestEvent.self) {
                metadata["conversationId"] = .string(payload.conversation_id.uuidString)
            }

        case .providerTagsRequest:
            if let payload = envelope.decode(ProviderTagsRequestEvent.self) {
                metadata["requestId"] = .string(payload.request_id)
            }

        default:
            break
        }

        return metadata
    }

    func logOutbound(_ envelope: RealtimeEventEnvelope) {
        if shouldRedactPayload(for: envelope.type) {
            logger.info(
                "WebSocket outbound [\(envelope.type.rawValue)] (payload redacted)",
                metadata: metadataForOutbound(envelope)
            )
            return
        }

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

    func logInbound(_ envelope: RealtimeEventEnvelope) {
        if shouldRedactPayload(for: envelope.type) {
            logger.info(
                "WebSocket inbound [\(envelope.type.rawValue)] \(redactedDescription(for: envelope))",
                metadata: metadataForInbound(envelope)
            )
            return
        }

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

        logger.info("Received websocket event", metadata: metadataForInbound(envelope))
    }

    func shouldRedactPayload(for type: RealtimeEventType) -> Bool {
        switch type {
        case .conversationListResponse,
             .conversationHistoryResponse,
             .historySyncRequest,
             .historySyncResponse:
            return true
        default:
            return false
        }
    }

    func redactedDescription(for envelope: RealtimeEventEnvelope) -> String {
        switch envelope.type {
        case .conversationListResponse:
            if let payload = envelope.decode(ConversationListResponseEvent.self) {
                return "(payload redacted, conversationCount=\(payload.conversations.count))"
            }
        case .conversationHistoryResponse:
            if let payload = envelope.decode(ConversationHistoryResponseEvent.self) {
                return "(payload redacted, messageCount=\(payload.messages.count))"
            }
        case .historySyncRequest:
            if let payload = envelope.decode(HistorySyncRequestEvent.self) {
                return "(payload redacted, outboundMessageCount=\(payload.messages.count))"
            }
        case .historySyncResponse:
            if let payload = envelope.decode(HistorySyncResponseEvent.self) {
                return "(payload redacted, messageCount=\(payload.messages.count))"
            }
        default:
            break
        }
        return "(payload redacted)"
    }

    func metadataForInbound(_ envelope: RealtimeEventEnvelope) -> Logger.Metadata {
        switch envelope.type {
        case .error:
            if let payload = envelope.decode(ErrorEvent.self) {
                return [
                    "eventKind": .string("error"),
                    "message": .string(payload.error.message)
                ]
            }

        case .conversationCreated:
            if let payload = envelope.decode(ConversationCreatedEvent.self) {
                return [
                    "eventKind": .string("conversation.created"),
                    "conversationId": .string(payload.conversation_id.uuidString)
                ]
            }

        case .conversationUpdated:
            if let payload = envelope.decode(ConversationUpdatedEvent.self) {
                return [
                    "eventKind": .string("conversation.updated"),
                    "conversationId": .string(payload.conversation_id.uuidString)
                ]
            }

        case .conversationDeleted:
            if let payload = envelope.decode(ConversationDeletedEvent.self) {
                return [
                    "eventKind": .string("conversation.deleted"),
                    "conversationId": .string(payload.conversation_id.uuidString)
                ]
            }

        case .conversationListResponse:
            if let payload = envelope.decode(ConversationListResponseEvent.self) {
                return [
                    "eventKind": .string("conversation.list.response"),
                    "requestId": .string(payload.request_id.uuidString),
                    "conversationCount": .string(String(payload.conversations.count))
                ]
            }

        case .conversationHistoryResponse:
            if let payload = envelope.decode(ConversationHistoryResponseEvent.self) {
                return [
                    "eventKind": .string("conversation.history.response"),
                    "requestId": .string(payload.request_id.uuidString),
                    "conversationId": .string(payload.conversation_id.uuidString),
                    "messageCount": .string(String(payload.messages.count))
                ]
            }

        case .historySyncResponse:
            if let payload = envelope.decode(HistorySyncResponseEvent.self) {
                return [
                    "eventKind": .string("history.sync.response"),
                    "requestId": .string(payload.request_id.uuidString),
                    "conversationId": .string(payload.conversation_id.uuidString),
                    "messageCount": .string(String(payload.messages.count))
                ]
            }

        case .providerTagsResponse:
            if let payload = envelope.decode(ProviderTagsResponseEvent.self) {
                return [
                    "eventKind": .string("provider.tags.response"),
                    "requestId": .string(payload.request_id)
                ]
            }

        case .conversationItemAdded:
            if let payload = envelope.decode(ConversationItemAddedEvent.self) {
                return [
                    "eventKind": .string("conversation.item.added"),
                    "conversationId": .string(payload.conversation_id.uuidString),
                    "messageId": .string(payload.message.id.uuidString)
                ]
            }

        case .conversationItemUpdated:
            if let payload = envelope.decode(ConversationItemUpdatedEvent.self) {
                return [
                    "eventKind": .string("conversation.item.updated"),
                    "conversationId": .string(payload.conversation_id.uuidString),
                    "messageId": .string(payload.message.id.uuidString)
                ]
            }

        case .conversationItemIgnored:
            if let payload = envelope.decode(ConversationItemIgnoredEvent.self) {
                return [
                    "eventKind": .string("conversation.item.ignored"),
                    "messageId": .string(payload.message_id.uuidString)
                ]
            }

        case .conversationResponseCreated:
            if let payload = envelope.decode(ConversationResponseCreatedEvent.self) {
                return [
                    "eventKind": .string("conversation.response.created"),
                    "conversationId": .string(payload.conversation_id.uuidString),
                    "responseId": .string(payload.response_id.uuidString),
                    "model": .string(payload.model)
                ]
            }

        case .conversationResponseCompleted:
            if let payload = envelope.decode(ConversationResponseCompletedEvent.self) {
                return [
                    "eventKind": .string("conversation.response.completed"),
                    "conversationId": .string(payload.conversation_id.uuidString),
                    "responseId": .string(payload.response_id.uuidString)
                ]
            }

        case .conversationResponseFailed:
            if let payload = envelope.decode(ConversationResponseFailedEvent.self) {
                return [
                    "eventKind": .string("conversation.response.failed"),
                    "conversationId": .string(payload.conversation_id.uuidString),
                    "responseId": .string(payload.response_id.uuidString),
                    "error": .string(payload.error.message)
                ]
            }

        case .conversationResponseCancelled:
            if let payload = envelope.decode(ConversationResponseCancelledEvent.self) {
                return [
                    "eventKind": .string("conversation.response.cancelled"),
                    "conversationId": .string(payload.conversation_id.uuidString),
                    "responseId": .string(payload.response_id.uuidString)
                ]
            }

        default:
            break
        }

        return [
            "eventKind": .string(envelope.type.rawValue)
        ]
    }
}
