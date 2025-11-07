import Foundation
import Logging

private typealias MetadataValue = Logger.MetadataValue

/// Native v2 capability for Ollama HTTP providers.
///
/// Translates provider-level requests into REST calls and returns completed
/// response payloads without exposing streaming events upstream.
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
        let snapshot: ProviderSnapshot
        let conversationID: UUID?
        let responseID: UUID?

        init(
            snapshot: ProviderSnapshot,
            conversationID: UUID? = nil,
            responseID: UUID? = nil
        ) {
            self.snapshot = snapshot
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
            metadata["providerKind"] = .string(snapshot.kind.rawValue)
            metadata["connectionType"] = .string(snapshot.connectionType.rawValue)
            if snapshot.baseURL.isEmpty == false {
                metadata["baseURL"] = .string(snapshot.baseURL)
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

    private enum InferenceComputationOutcome: Sendable {
        case completed(text: String, tokenCount: Int)
        case cancelled
        case failed(message: String)
    }

    private let snapshot: ProviderSnapshot
    private let keychain: KeychainClient
    private let networkClient: NetworkClient
    private let dateProvider: @Sendable () -> Date
    private let uuidProvider: @Sendable () -> UUID
    private let logger = Logger(label: "Capabilities.OllamaLlmCapability")

    private var conversationSequences: [UUID: Int] = [:]
    private var responseTasks: [UUID: Task<InferenceComputationOutcome, Never>] = [:]
    private var pendingCancellations: Set<UUID> = []

    init(
        snapshot: ProviderSnapshot,
        keychain: KeychainClient = .live,
        networkClient: NetworkClient = .live(),
        dateProvider: @escaping @Sendable () -> Date = Date.init,
        uuidProvider: @escaping @Sendable () -> UUID = UUID.init
    ) {
        self.snapshot = snapshot
        self.keychain = keychain
        self.networkClient = networkClient
        self.dateProvider = dateProvider
        self.uuidProvider = uuidProvider
    }

    nonisolated var modelProvisioning: ModelProvisioning? { nil }
    nonisolated var conversationsFacet: LlmConversationsFacet? { NoopConversationsFacet() }

    nonisolated func listModels(_ request: LlmModelListRequest) async throws -> [String] {
        try await performListModels(request)
    }

    nonisolated func createResponse(_ request: LlmInferenceRequest) async throws -> LlmResponseResult {
        try await performCreateResponse(request)
    }

    nonisolated func cancelResponse(_ cancellation: LlmResponseCancellation) async throws {
        await cancel(taskFor: cancellation.responseID)
    }
}

private extension OllamaLlmCapability {
    func performListModels(_ request: LlmModelListRequest) async throws -> [String] {
        try Task.checkCancellation()
        let context = LogMetadataContext(snapshot: snapshot)
        logger.debug("Listing models", metadata: context.metadata())

        guard let urlRequest = Self.makeRequest(
            baseURL: snapshot.baseURL,
            path: "/api/tags",
            authKind: snapshot.authKind,
            credentials: snapshot.authCredentials,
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
        return models
    }

    func performCreateResponse(_ request: LlmInferenceRequest) async throws -> LlmResponseResult {
        try Task.checkCancellation()
        let requestContext = LogMetadataContext(
            snapshot: snapshot,
            conversationID: request.conversationID,
            responseID: request.responseID
        )

        if pendingCancellations.remove(request.responseID) != nil {
            logger.info(
                "Completion cancelled before start",
                metadata: requestContext.metadata()
            )
            return .cancelled(
                makeCancelledEvent(
                    conversationID: request.conversationID,
                    responseID: request.responseID
                )
            )
        }

        if responseTasks[request.responseID] != nil {
            logger.warning(
                "Duplicate createResponse invocation",
                metadata: requestContext.metadata()
            )
            throw ProviderError.operationFailed("Response already in flight for \(request.responseID)")
        }

        logger.info(
            "Starting completion",
            metadata: requestContext.metadata([
            "model": MetadataValue.string(request.modelID),
            "promptLength": MetadataValue.stringConvertible(request.prompt.count)
        ])
    )

        let task = Task<InferenceComputationOutcome, Never> {
            do {
                guard let generateRequest = Self.makeRequest(
                    baseURL: snapshot.baseURL,
                    path: "/api/generate",
                    method: "POST",
                    body: try JSONEncoder().encode(
                        GenerateRequest(
                            model: request.modelID,
                            prompt: request.prompt
                        )
                    ),
                    timeout: 600,
                    authKind: snapshot.authKind,
                    credentials: snapshot.authCredentials,
                    keychain: keychain
                ) else {
                    throw URLError(.badURL)
                }

                let (stream, response) = try await networkClient.stream(generateRequest)
                guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                    throw URLError(.badServerResponse)
                }

                var accumulated = ""
                var didComplete = false
                var tokenCount = 0

                for try await data in stream {
                    try Task.checkCancellation()
                    guard data.isEmpty == false else { continue }
                    let chunk = try JSONDecoder().decode(GenerateChunk.self, from: data)

                    if let delta = chunk.response, delta.isEmpty == false {
                        accumulated.append(delta)
                        tokenCount += 1
                    }

                    if chunk.done == true {
                        didComplete = true
                        break
                    }
                }

                try Task.checkCancellation()

                if didComplete == false {
                    didComplete = true
                }

                return .completed(text: accumulated, tokenCount: tokenCount)
            } catch is CancellationError {
                return .cancelled
            } catch {
                return .failed(message: error.localizedDescription)
            }
        }

        responseTasks[request.responseID] = task
        let outcome = await task.value
        responseTasks.removeValue(forKey: request.responseID)

        switch outcome {
        case let .completed(text, tokenCount):
            logger.info(
                "Completion finished",
                metadata: requestContext.metadata([
                    "tokenCount": MetadataValue.stringConvertible(tokenCount)
                ])
            )

            let now = dateProvider()
            let message = ConversationItemAddedEvent(
                conversationID: request.conversationID,
                messageID: uuidProvider(),
                seq: nextSequence(for: request.conversationID),
                role: .assistant,
                text: text,
                createdAt: now,
                updatedAt: now,
                isDeleted: false
            )
            let completed = ConversationResponseCompletedEvent(
                conversationID: request.conversationID,
                responseID: request.responseID,
                updatedAt: now
            )
            return .completed(message: message, completion: completed)

        case .cancelled:
            let cancelled = makeCancelledEvent(
                conversationID: request.conversationID,
                responseID: request.responseID
            )
            logger.info(
                "Completion cancelled",
                metadata: requestContext.metadata()
            )
            return .cancelled(cancelled)

        case let .failed(message):
            let failure = ConversationResponseFailedEvent(
                conversationID: request.conversationID,
                responseID: request.responseID,
                error: RealtimeErrorPayload(
                    message: message,
                    details: [
                        "providerKind": snapshot.kind.rawValue,
                        "connectionType": snapshot.connectionType.rawValue
                    ]
                ),
                updatedAt: dateProvider()
            )
            logger.error(
                "Completion failed",
                metadata: requestContext.metadata([
                    "error": .string(message)
                ])
            )
            return .failed(failure)
        }
    }
}

private extension OllamaLlmCapability {
    func cancel(taskFor responseID: UUID) async {
        if let task = responseTasks[responseID] {
            task.cancel()
        } else {
            pendingCancellations.insert(responseID)
        }
    }

    func nextSequence(for conversationID: UUID) -> Int {
        let next = conversationSequences[conversationID, default: 0] + 1
        conversationSequences[conversationID] = next
        return next
    }

    func makeCancelledEvent(
        conversationID: UUID,
        responseID: UUID
    ) -> ConversationResponseCancelledEvent {
        ConversationResponseCancelledEvent(
            conversationID: conversationID,
            responseID: responseID,
            updatedAt: dateProvider()
        )
    }
}

private extension OllamaLlmCapability {
    static func makeRequest(
        baseURL: String,
        path: String,
        method: String = "GET",
        body: Data? = nil,
        timeout: TimeInterval = 60,
        authKind: AuthKind,
        credentials: AuthCredentials?,
        keychain: KeychainClient
    ) -> URLRequest? {
        guard let url = resolveURL(baseURL: baseURL, path: path) else {
            return nil
        }

        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = method
        request.httpBody = body
        request.addValue("application/json", forHTTPHeaderField: "Content-Type")

        if let header = authorizationHeader(
            authKind: authKind,
            credentials: credentials ?? .none,
            keychain: keychain
        ) {
            request.addValue(header.value, forHTTPHeaderField: header.name)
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

extension OllamaLlmCapability.NetworkClient {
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
