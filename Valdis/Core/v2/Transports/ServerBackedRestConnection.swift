import Foundation
import Logging

final actor ServerBackedRestConnection: RestConnection {
    let policy: SessionPolicy

    private let baseURL: URL
    private let urlSession: URLSession
    private let codec: ServerBackedCodec
    private let logger: Logger

    init(
        descriptor: ProviderDescriptor,
        policy: SessionPolicy,
        codec: ServerBackedCodec,
        urlSession: URLSession = .shared,
        logger: Logger = Logger(label: "Transports.ServerBackedRest")
    ) throws {
        guard let baseURL = ServerBackedRestConnection.resolveHTTPBaseURL(from: descriptor.baseURL) else {
            throw ProviderError.capabilityUnavailable("Invalid base URL for REST transport")
        }

        self.policy = policy
        self.baseURL = baseURL
        self.urlSession = urlSession
        self.codec = codec
        self.logger = logger
    }

    deinit {
        logger.debug("Tearing down REST connection")
    }

    func send(_ command: TransportCommand) async throws {
        switch command.payload {
        case .rest(let restCommand):
            _ = try await execute(restCommand)
        case .envelope:
            throw TransportError.invalidCommandContext(expected: "rest")
        }
    }

    func execute(_ command: RestCommand) async throws -> ServerBackedSessionEvent? {
        let requestURL = try makeRequestURL(for: command.path)
        var request = URLRequest(url: requestURL)
        request.httpMethod = command.method.httpVerb
        request.httpBody = command.body
        for (name, value) in command.headers {
            request.setValue(value, forHTTPHeaderField: name)
        }

        let (data, response) = try await urlSession.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw ProviderError.operationFailed("REST transport received non-HTTP response")
        }

        guard (200..<300).contains(httpResponse.statusCode) else {
            throw ProviderError.operationFailed("REST transport failed with status \(httpResponse.statusCode)")
        }

        guard data.isEmpty == false else {
            return nil
        }

        switch codec.decodeEvent(from: data) {
        case .success(let event):
            return .message(event)
        case .failure(let error):
            logger.error(
                "Failed to decode REST payload",
                metadata: ["reason": .string(String(describing: error))]
            )
            throw TransportError.codecFailure(error)
        }
    }

    func events() -> AsyncStream<ServerBackedSessionEvent> {
        AsyncStream { continuation in
            continuation.finish()
        }
    }

    func provisioningEvents() -> AsyncStream<ProvisionEvent> {
        AsyncStream { continuation in
            continuation.finish()
        }
    }

    func cancel(id: TransportCancellation) {
        logger.debug("Cancelling REST request", metadata: ["id": .stringConvertible(id)])
    }
}

private extension ServerBackedRestConnection {
    static func resolveHTTPBaseURL(from rawValue: String) -> URL? {
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.isEmpty == false else { return nil }

        guard var components = URLComponents(string: trimmed) else { return nil }
        guard let scheme = components.scheme?.lowercased() else { return nil }

        switch scheme {
        case "wss":
            components.scheme = "https"
        case "ws":
            components.scheme = "http"
        case "https", "http":
            break
        default:
            return nil
        }

        return components.url
    }

    func makeRequestURL(for path: String) throws -> URL {
        guard var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else {
            throw ProviderError.operationFailed("Failed to compose REST request URL")
        }
        components.path = ServerBackedRestConnection.join(base: components.path, addition: path)
        guard let url = components.url else {
            throw ProviderError.operationFailed("Failed to build REST request URL")
        }
        return url
    }

    static func join(base: String, addition: String) -> String {
        switch (base.hasSuffix("/"), addition.hasPrefix("/")) {
        case (true, true):
            return base + addition.dropFirst()
        case (false, false):
            return base + "/" + addition
        default:
            return base + addition
        }
    }
}

private extension RestCommand.Method {
    var httpVerb: String {
        rawValue.uppercased()
    }
}
