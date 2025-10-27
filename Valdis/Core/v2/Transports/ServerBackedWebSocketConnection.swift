import Foundation
import Logging

actor ServerBackedWebSocketConnection: WebSocketConnection {
    nonisolated let policy: SessionPolicy

    private let codec: ServerBackedCodec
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

        let request = try Self.makeRealtimeRequest(descriptor: descriptor, keychain: keychain)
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

    static func makeRealtimeRequest(
        descriptor: ProviderDescriptor,
        keychain: KeychainClient
    ) throws -> URLRequest {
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

        return request
    }
}
