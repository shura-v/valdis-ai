import Foundation
import Logging

actor ServerBackedWebSocketConnection: WebSocketConnection {
    let policy: SessionPolicy

    private let codec: ServerBackedCodec
    private let logger: Logger
    private let urlSession: URLSession
    private var task: URLSessionWebSocketTask?
    private var receiveTask: Task<Void, Never>?
    private let eventStream: AsyncStream<ServerBackedSessionEvent>
    private var eventContinuation: AsyncStream<ServerBackedSessionEvent>.Continuation?
    private let provisioningStream: AsyncStream<ProvisionEvent>
    private var provisioningContinuation: AsyncStream<ProvisionEvent>.Continuation?

    init(
        descriptor: ProviderDescriptor,
        policy: SessionPolicy,
        codec: ServerBackedCodec,
        keychain: KeychainClient,
        urlSession: URLSession = .shared,
        logger: Logger = Logger(label: "Transports.ServerBackedWebSocket")
    ) throws {
        self.policy = policy
        self.codec = codec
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

        try openConnection(descriptor: descriptor, keychain: keychain)
    }

    deinit {
        receiveTask?.cancel()
        task?.cancel(with: .goingAway, reason: nil)
        eventContinuation?.finish()
        provisioningContinuation?.finish()
    }

    func send(_ command: TransportCommand) async throws {
        switch command.payload {
        case .envelope(let event):
            let encoded = codec.encodeEvent(event)
            switch encoded {
            case .success(let data):
                try await task?.send(.data(data))
            case .failure(let error):
                throw TransportError.codecFailure(error)
            }
        case .rest:
            throw TransportError.invalidCommandContext(expected: "envelope")
        }
    }

    func events() -> AsyncStream<ServerBackedSessionEvent> {
        eventStream
    }

    func provisioningEvents() -> AsyncStream<ProvisionEvent> {
        provisioningStream
    }

    func cancel(id: TransportCancellation) {
        logger.debug("Transport cancellation requested", metadata: ["id": .stringConvertible(id)])
    }
}

private extension ServerBackedWebSocketConnection {
    func openConnection(descriptor: ProviderDescriptor, keychain: KeychainClient) throws {
        guard let endpoint = ServerBackedEndpoint(rawValue: descriptor.baseURL) else {
            throw ProviderError.capabilityUnavailable("Invalid base URL for WebSocket transport")
        }

        guard let url = endpoint.appendingRealtimePath("/api/v1/realtime") else {
            throw ProviderError.capabilityUnavailable("Failed to build realtime endpoint URL")
        }

        var request = URLRequest(url: url)
        let resolved = try descriptor.authCredentials.resolved(using: keychain)
        if let header = resolved.authorizationHeader {
            request.setValue(header.value, forHTTPHeaderField: header.name)
        }

        let task = urlSession.webSocketTask(with: request)
        self.task = task
        task.resume()
        eventContinuation?.yield(.connected)

        receiveTask = Task { await self.pumpMessages() }
    }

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

        switch codec.decodeEvent(from: payload) {
        case .success(let event):
            eventContinuation?.yield(.message(event))
        case .failure(let error):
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
}
