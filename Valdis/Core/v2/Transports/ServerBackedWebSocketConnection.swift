import Foundation
import Logging

actor ServerBackedWebSocketConnection: WebSocketConnection {
    nonisolated let policy: SessionPolicy

    nonisolated internal let logger: Logger
    private let urlSession: URLSession
    let snapshot: ProviderSnapshot
    private let keychain: KeychainClient
    private var task: URLSessionWebSocketTask?
    nonisolated private let eventStream: AsyncStream<RealtimeSessionEvent>
    private var eventContinuation: AsyncStream<RealtimeSessionEvent>.Continuation?
    nonisolated private let provisioningStream: AsyncStream<ProvisionEvent>
    private var provisioningContinuation: AsyncStream<ProvisionEvent>.Continuation?
    private var connectionLoopTask: Task<Void, Never>?
    private var shouldReconnect = true
    private var isConnected = false
    private let blocks: RealtimeBlocksRegistry?
    private var pendingBlocks = ServerBackedPendingBlockTracker()
    internal let chunker: ServerBackedRealtimeChunker
    internal let chunkAccumulator = ServerBackedRealtimeChunkAccumulator()
    internal let outgoingHistoryChunks = ServerBackedOutgoingHistoryChunks()

    init(
        snapshot: ProviderSnapshot,
        policy: SessionPolicy,
        keychain: KeychainClient,
        blocks: RealtimeBlocksRegistry? = nil,
        urlSession: URLSession = .shared,
        logger: Logger = Logger(label: "Transports.ServerBackedWebSocket")
    ) throws {
        self.policy = policy
        self.logger = logger
        self.urlSession = urlSession
        self.snapshot = snapshot
        self.keychain = keychain
        self.blocks = blocks

        let eventPair = AsyncStream.makeStream(
            of: RealtimeSessionEvent.self,
            bufferingPolicy: .bufferingOldest(policy.eventBufferLimit)
        )
        eventStream = eventPair.stream
        eventContinuation = eventPair.continuation

        let provisioningPair = AsyncStream.makeStream(of: ProvisionEvent.self, bufferingPolicy: .unbounded)
        provisioningStream = provisioningPair.stream
        provisioningContinuation = provisioningPair.continuation
        chunker = ServerBackedRealtimeChunker(providerLimit: snapshot.realtimePayloadLimitBytes)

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
        logger.debug(
            "WebSocket connection loop starting",
            metadata: ["baseURL": .string(snapshot.baseURL)]
        )
        connectionLoopTask = Task { await self.connectionLoop() }
    }

    deinit {
        shouldReconnect = false
        connectionLoopTask?.cancel()
        task?.cancel(with: .goingAway, reason: nil)
        eventContinuation?.finish()
        provisioningContinuation?.finish()
        pendingBlocks.reset()
    }

    func send(_ command: TransportCommand) async throws {
        logCommand(command)

        guard let task else {
            throw TransportError.localFailure("WebSocket connection is not established")
        }

        switch command.payload {
        case .realtime(let envelope):
            do {
                let (envelopes, chunkInfo) = try chunkedEnvelopes(for: envelope)
                if let info = chunkInfo {
                    await outgoingHistoryChunks.register(requestID: info.requestID, chunkCount: info.chunkCount)
                }
                for chunk in envelopes {
                    try await sendRealtimeEnvelope(chunk, over: task)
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
        logger.info(
            "WebSocket shutdown requested",
            metadata: [
                "baseURL": .string(snapshot.baseURL),
                "taskState": .string(task.map { Self.taskStateDescription($0.state) } ?? "nil"),
                "isConnected": .string(isConnected.description)
            ]
        )
        shouldReconnect = false
        connectionLoopTask?.cancel()
        await cleanupConnection()
        task?.cancel(with: .goingAway, reason: nil)
        task = nil
        eventContinuation?.finish()
        provisioningContinuation?.finish()
        await chunkAccumulator.reset()
        await outgoingHistoryChunks.reset()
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
        case .conversationTitleRegenerateRequest:
            if let payload = envelope.decode(ConversationTitleRegenerateRequestEvent.self) {
                return [
                    "eventKind": .string("conversation.title.regenerate"),
                    "conversationId": .string(payload.conversation_id.uuidString),
                    "force": .stringConvertible(payload.force)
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

        case .conversationResponseCancel:
            if let payload = envelope.decode(ConversationResponseCancelRequestEvent.self) {
                return [
                    "eventKind": .string("conversation.response.cancel"),
                    "conversationId": .string(payload.conversation_id.uuidString)
                ]
            }

        case .conversationItemUpdateRequest:
            if let payload = envelope.decode(ConversationItemUpdateRequestEvent.self) {
                return [
                    "eventKind": .string("conversation.item.update.request"),
                    "conversationId": .string(payload.conversation_id.uuidString),
                    "messageId": .string(payload.message_id.uuidString)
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

private extension ServerBackedWebSocketConnection {
    func connectionLoop() async {
        while shouldReconnect && Task.isCancelled == false {
            do {
                logger.debug(
                    "WebSocket connection loop attempt",
                    metadata: ["baseURL": .string(snapshot.baseURL)]
                )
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
            metadata: [
                "baseURL": .string(snapshot.baseURL),
                "taskState": .string(Self.taskStateDescription(task.state))
            ]
        )
    }

    func readLoop() async throws {
        guard let task else {
            throw TransportError.localFailure("WebSocket connection is not established")
        }

        logger.debug(
            "WebSocket read loop started",
            metadata: ["baseURL": .string(snapshot.baseURL)]
        )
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
        logger.debug(
            "WebSocket cleanup connection",
            metadata: [
                "baseURL": .string(snapshot.baseURL),
                "taskState": .string(task.map { Self.taskStateDescription($0.state) } ?? "nil"),
                "isConnected": .string(isConnected.description)
            ]
        )
        task?.cancel(with: .goingAway, reason: nil)
        task = nil
        isConnected = false
        await chunkAccumulator.reset()
        await outgoingHistoryChunks.reset()
        pendingBlocks.reset()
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
            if realtimeEvent is RealtimeReadyEvent {
                logger.info(
                    "WebSocket ready received",
                    metadata: ["baseURL": .string(snapshot.baseURL)]
                )
                if isConnected == false {
                    isConnected = true
                    eventContinuation?.yield(.connected)
                }
                return
            }
            let envelope = try RealtimeEventEnvelope(realtimeEvent)
            logInbound(envelope)
            handleAcknowledgement(for: envelope)
            if let processed = await processInboundEnvelope(envelope) {
                eventContinuation?.yield(.message(processed))
            }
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
        let wasConnected = isConnected
        isConnected = false
        let closeContext = makeCloseContext(for: task, error: error)
        var resolvedWillRetry = willRetry
        if let code = closeContext.closeCode,
           code == Int(URLSessionWebSocketTask.CloseCode.policyViolation.rawValue)
        {
            shouldReconnect = false
            resolvedWillRetry = false
        }
        if wasConnected {
            await recordPendingBlocksOnDisconnect(context: closeContext)
        }
        logger.error(
            "WebSocket receive failed",
            metadata: [
                "error": .string(String(describing: error)),
                "closeCode": .string(closeContext.closeCode.map(String.init) ?? "nil"),
                "closeReason": .string(closeContext.closeReason ?? "nil"),
                "taskState": .string(task.map { Self.taskStateDescription($0.state) } ?? "nil"),
                "wasConnected": .string(wasConnected.description),
                "willRetry": .string((shouldReconnect && resolvedWillRetry).description)
            ]
        )
        let friendlyReason: String?
        if let code = closeContext.closeCode,
           code == Int(URLSessionWebSocketTask.CloseCode.policyViolation.rawValue)
        {
            friendlyReason = "Server password rejected. Check the password in Settings."
        } else {
            friendlyReason = closeContext.closeReason
        }
        let disconnection = RealtimeSessionDisconnection(
            reason: friendlyReason ?? closeContext.errorDescription ?? error.localizedDescription,
            willRetry: shouldReconnect && resolvedWillRetry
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

    static func taskStateDescription(_ state: URLSessionTask.State) -> String {
        switch state {
        case .running:
            return "running"
        case .suspended:
            return "suspended"
        case .canceling:
            return "canceling"
        case .completed:
            return "completed"
        @unknown default:
            return "unknown"
        }
    }
}

extension ServerBackedWebSocketConnection {
    func trackPendingSend(
        _ envelope: RealtimeEventEnvelope,
        payloadBytes: Int? = nil,
        payloadLimitBytes: Int? = nil
    ) {
        guard isConnected, blocks != nil else { return }
        pendingBlocks.trackSend(
            envelope,
            payloadBytes: payloadBytes,
            payloadLimitBytes: payloadLimitBytes
        )
    }

    func handleAcknowledgement(for envelope: RealtimeEventEnvelope) {
        guard blocks != nil else { return }
        pendingBlocks.handleAcknowledgement(envelope)
    }

    func recordPendingBlocksOnDisconnect(context: RealtimeBlockContext = RealtimeBlockContext()) async {
        guard let blocks else {
            pendingBlocks.reset()
            return
        }
        let entries = pendingBlocks.consumePendingKinds()
        guard entries.isEmpty == false else { return }
        for entry in entries {
            await blocks.recordDisconnectAfterSend(
                kind: entry.kind,
                snapshot: snapshot,
                conversationID: entry.conversationID,
                context: RealtimeBlockContext(
                    payloadBytes: entry.payloadBytes,
                    payloadLimitBytes: entry.payloadLimitBytes,
                    closeCode: context.closeCode,
                    closeReason: context.closeReason,
                    errorDescription: context.errorDescription
                )
            )
        }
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
    func makeCloseContext(
        for task: URLSessionWebSocketTask?,
        error: Error
    ) -> RealtimeBlockContext {
        RealtimeBlockContext(
            closeCode: closeCode(from: task),
            closeReason: closeReason(from: task),
            errorDescription: String(describing: error)
        )
    }

    func closeCode(from task: URLSessionWebSocketTask?) -> Int? {
        guard let task else { return nil }
        let code = task.closeCode
        guard code != .invalid else { return nil }
        return Int(code.rawValue)
    }

    func closeReason(from task: URLSessionWebSocketTask?) -> String? {
        guard
            let data = task?.closeReason,
            data.isEmpty == false,
            let reason = String(data: data, encoding: .utf8)
        else {
            return nil
        }
        let normalized = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        return normalized.isEmpty ? nil : normalized
    }
}
