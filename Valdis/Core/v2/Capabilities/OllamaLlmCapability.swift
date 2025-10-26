import Foundation
import Logging

private typealias MetadataValue = Logger.MetadataValue

/// Native v2 capability for Ollama HTTP providers.
///
/// Translates provider-level requests into REST calls without routing through the
/// legacy `LLMProvider` stack. Events are emitted directly via `LlmSessionEvent`
/// to match the new session pipeline.
final actor OllamaLlmCapability: LlmCapability {
    struct NetworkClient: Sendable {
        var data: @Sendable (_ request: URLRequest) async throws -> (Data, URLResponse)
        var stream: @Sendable (_ request: URLRequest) async throws -> (AsyncThrowingStream<Data, Error>, URLResponse)

        init(
            data: @escaping @Sendable (_ request: URLRequest) async throws -> (Data, URLResponse),
            stream: @escaping @Sendable (_ request: URLRequest) async throws -> (AsyncThrowingStream<Data, Error>, URLResponse)
        ) {
            self.data = data
            self.stream = stream
        }
    }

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

    private struct TagsResponse: Decodable, Sendable {
        struct Tag: Decodable, Sendable { let name: String }
        let models: [Tag]
    }

    private struct GenerateRequest: Encodable, Sendable {
        let model: String
        let prompt: String
        let stream: Bool = true
    }

    private struct GenerateChunk: Decodable, Sendable {
        let response: String?
        let done: Bool?
    }

    private let descriptor: ProviderDescriptor
    private let keychain: KeychainClient
    private let networkClient: NetworkClient
    private let eventBufferLimit: Int
    private let dateProvider: @Sendable () -> Date
    private let uuidProvider: @Sendable () -> UUID
    private let logger = Logger(label: "Capabilities.OllamaLlmCapability")

    private var continuation: AsyncStream<LlmSessionEvent>.Continuation?
    private var continuationIdentifier: ObjectIdentifier?
    private var responseTasks: [UUID: Task<Void, Never>] = [:]
    private var conversationSequences: [UUID: Int] = [:]
    private var hasEmittedConnected = false
    private var pendingEvents: [LlmSessionEvent] = []

    init(
        descriptor: ProviderDescriptor,
        keychain: KeychainClient = .live,
        networkClient: NetworkClient = .live(),
        eventBufferLimit: Int = SessionPolicy().eventBufferLimit,
        dateProvider: @escaping @Sendable () -> Date = Date.init,
        uuidProvider: @escaping @Sendable () -> UUID = UUID.init
    ) {
        self.descriptor = descriptor
        self.keychain = keychain
        self.networkClient = networkClient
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
}

private extension OllamaLlmCapability {
    func performListModels(_ request: LlmModelListRequest) async throws {
        try Task.checkCancellation()
        let context = LogMetadataContext(descriptor: descriptor)
        logger.debug("Listing models", metadata: context.metadata())

        guard let urlRequest = Self.makeRequest(
            baseURL: descriptor.baseURL,
            path: "/api/tags",
            authKind: descriptor.authKind,
            credentials: descriptor.authCredentials,
            keychain: keychain
        ) else {
            throw URLError(.badURL)
        }

        let (data, response) = try await networkClient.data(urlRequest)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }

        let decoded = try JSONDecoder().decode(TagsResponse.self, from: data)
        let models = decoded.models.map(\.name).sorted()
        logger.debug(
            "Models received",
            metadata: context.metadata([
                "modelCount": MetadataValue.stringConvertible(models.count)
            ])
        )

        let responseEvent = ServerBackedProviderModelListResponseEvent(
            requestID: request.requestID.uuidString,
            models: models.map { model in ServerBackedProviderModelListResponseEvent.Model(id: model) }
        )
        emit(.providerModelListResponse(responseEvent))
    }

    func performCreateResponse(_ request: LlmInferenceRequest) async throws {
        try Task.checkCancellation()
        let requestContext = LogMetadataContext(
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
            "Starting streaming completion",
            metadata: requestContext.metadata([
                "model": MetadataValue.string(request.modelID),
                "promptLength": MetadataValue.stringConvertible(request.prompt.count)
            ])
        )

        let descriptor = self.descriptor
        let keychain = self.keychain
        let networkClient = self.networkClient
        let dateProvider = self.dateProvider
        let uuidProvider = self.uuidProvider

        let task = Task<Void, Never> { [weak self, request, descriptor, keychain, networkClient, dateProvider, uuidProvider, requestContext] in
            guard let self else { return }

            self.logger.debug(
                "Emitting responseCreated",
                metadata: requestContext.metadata()
            )

            let created = ServerBackedLLMResponseCreatedEvent(
                conversationID: request.conversationID,
                responseID: request.responseID,
                createdAt: dateProvider(),
                model: request.modelID
            )
            await self.emit(.responseCreated(created))

            var accumulated = ""
            var didComplete = false
            var tokenCount = 0

            do {
                guard let generateRequest = Self.makeRequest(
                    baseURL: descriptor.baseURL,
                    path: "/api/generate",
                    method: "POST",
                    body: try JSONEncoder().encode(
                        GenerateRequest(
                            model: request.modelID,
                            prompt: request.prompt
                        )
                    ),
                    timeout: 600,
                    authKind: descriptor.authKind,
                    credentials: descriptor.authCredentials,
                    keychain: keychain
                ) else {
                    throw URLError(.badURL)
                }

                let (stream, response) = try await networkClient.stream(generateRequest)
                guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                    throw URLError(.badServerResponse)
                }

                for try await data in stream {
                    try Task.checkCancellation()
                    guard data.isEmpty == false else { continue }
                    let chunk = try JSONDecoder().decode(GenerateChunk.self, from: data)

                    if let delta = chunk.response, delta.isEmpty == false {
                        accumulated.append(delta)
                        tokenCount += 1
                        self.logger.trace(
                            "Token received",
                            metadata: requestContext.metadata([
                                "tokenIndex": MetadataValue.stringConvertible(tokenCount),
                                "chunkLength": MetadataValue.stringConvertible(delta.count)
                            ])
                        )
                    }

                    if chunk.done == true {
                        didComplete = true
                        self.logger.debug(
                            "Provider signalled completion",
                            metadata: requestContext.metadata([
                                "tokenCount": MetadataValue.stringConvertible(tokenCount)
                            ])
                        )
                        break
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
        let cancellationContext = LogMetadataContext(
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
        let context = LogMetadataContext(descriptor: descriptor)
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

    func emit(_ event: LlmSessionEvent) {
        let context = LogMetadataContext(descriptor: descriptor)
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
            metadata: LogMetadataContext(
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
            metadata: LogMetadataContext(descriptor: descriptor).metadata()
        )
    }
}

private extension OllamaLlmCapability {
    static func makeRequest(
        baseURL: String,
        path: String,
        method: String = "GET",
        body: Data? = nil,
        timeout: TimeInterval = 5,
        authKind: AuthKind,
        credentials: AuthCredentials,
        keychain: KeychainClient
    ) -> URLRequest? {
        guard let url = resolveURL(baseURL: baseURL, path: path) else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = timeout
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        if let header = authorizationHeader(
            authKind: authKind,
            credentials: credentials,
            keychain: keychain
        ) {
            request.setValue(header.value, forHTTPHeaderField: header.name)
        }
        return request
    }

    static func resolveURL(baseURL: String, path: String) -> URL? {
        guard var url = URL(string: baseURL) else { return nil }

        let trimmedPath = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard trimmedPath.isEmpty == false else { return url }

        let parts = trimmedPath.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        let pathComponents = parts.first.map { $0.split(separator: "/").map(String.init) } ?? []

        for component in pathComponents where component.isEmpty == false {
            url.appendPathComponent(component)
        }

        guard parts.count == 2, let query = parts.last else {
            return url
        }

        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        components?.percentEncodedQuery = String(query)
        return components?.url
    }

    static func authorizationHeader(
        authKind: AuthKind,
        credentials: AuthCredentials,
        keychain: KeychainClient
    ) -> HTTPHeader? {
        guard authKind == .bearer else { return nil }
        do {
            let resolved = try credentials.resolved(using: keychain)
            return resolved.authorizationHeader
        } catch {
            return nil
        }
    }
}

private extension OllamaLlmCapability.NetworkClient {
    static func live(session: URLSession = .shared) -> Self {
        Self(
            data: { request in
                try await session.data(for: request)
            },
            stream: { request in
                let (bytes, response) = try await session.bytes(for: request)
                let stream = AsyncThrowingStream<Data, Error> { continuation in
                    let worker = Task<Void, Never> {
                        do {
                            for try await line in bytes.lines {
                                if Task.isCancelled { break }
                                guard line.isEmpty == false else { continue }
                                guard let data = line.data(using: .utf8) else { continue }
                                continuation.yield(data)
                            }
                            continuation.finish()
                        } catch is CancellationError {
                            continuation.finish()
                        } catch {
                            continuation.finish(throwing: error)
                        }
                    }
                    continuation.onTermination = { _ in
                        worker.cancel()
                    }
                }
                return (stream, response)
            }
        )
    }
}
