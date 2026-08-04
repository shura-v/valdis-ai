#if os(macOS)
import AppKit
import Foundation
import MCP
import Network

actor MCPAuthorizationCoordinator: OAuthAuthorizationDelegate {
    typealias OpenURL = @Sendable (URL) async -> Bool

    private let callbackTimeout: Duration
    private let openURL: OpenURL
    private var tokenStorage: MCPAuthorizationTokenStorage
    private var loopbackServer: MCPOAuthLoopbackServer?
    private var isSignInPrepared = false

    init(
        tokenStorage: InMemoryTokenStorage = InMemoryTokenStorage(),
        callbackTimeout: Duration = .seconds(300),
        openURL: @escaping OpenURL = MCPAuthorizationCoordinator.openInDefaultBrowser
    ) {
        self.callbackTimeout = callbackTimeout
        self.openURL = openURL
        self.tokenStorage = MCPAuthorizationTokenStorage(storage: tokenStorage)
    }

    func prepareSignIn() async throws -> URL {
        let previousServer = loopbackServer
        let server = MCPOAuthLoopbackServer()
        loopbackServer = server
        isSignInPrepared = false

        do {
            await previousServer?.stop()
            try Task.checkCancellation()
            guard loopbackServer === server else {
                throw CancellationError()
            }

            let redirectURL = try await server.start()
            try Task.checkCancellation()
            guard loopbackServer === server else {
                throw CancellationError()
            }
            isSignInPrepared = true
            return redirectURL
        } catch {
            await server.stop()
            clear(server: server)
            throw error
        }
    }

    func tokenStorageForAuthorization() -> any TokenStorage {
        tokenStorage
    }

    func presentAuthorizationURL(_ url: URL) async throws -> URL {
        guard isSignInPrepared, let server = loopbackServer else {
            throw AppError(code: .mcp(.authorizationNotPrepared))
        }
        isSignInPrepared = false

        guard await openURL(url) else {
            await server.stop()
            clear(server: server)
            throw AppError(code: .mcp(.authorizationBrowserOpenFailed))
        }

        do {
            let callbackURL = try await server.waitForCallback(timeout: callbackTimeout)
            clear(server: server)
            return callbackURL
        } catch {
            clear(server: server)
            throw error
        }
    }

    func signOut() async {
        let invalidatedStorage = tokenStorage
        tokenStorage = MCPAuthorizationTokenStorage()
        invalidatedStorage.invalidate()
        await cancelSignIn()
    }

    func cancelSignIn() async {
        await cancelCurrentSignIn()
    }

    private func cancelCurrentSignIn() async {
        let server = loopbackServer
        loopbackServer = nil
        isSignInPrepared = false
        await server?.stop()
    }

    private func clear(server: MCPOAuthLoopbackServer) {
        guard loopbackServer === server else { return }
        loopbackServer = nil
        isSignInPrepared = false
    }

    private static func openInDefaultBrowser(_ url: URL) async -> Bool {
        await MainActor.run {
            NSWorkspace.shared.open(url)
        }
    }
}

private actor MCPOAuthLoopbackServer {
    private static let callbackPath = "/callback"
    private static let maximumRequestSize = 16 * 1024

    private let queue = DispatchQueue(label: "MCP.OAuthLoopback")
    private var listener: NWListener?
    private var connection: NWConnection?
    private var redirectURL: URL?
    private var requestBuffer = Data()
    private var startContinuation: CheckedContinuation<URL, any Error>?
    private var callbackContinuation: CheckedContinuation<URL, any Error>?
    private var pendingCallbackURL: URL?
    private var timeoutTask: Task<Void, Never>?

    func start() async throws -> URL {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(
            host: NWEndpoint.Host("127.0.0.1"),
            port: .any
        )

        let newListener: NWListener
        do {
            newListener = try NWListener(using: parameters)
        } catch {
            throw Self.listenerAppError(from: error)
        }

        listener = newListener
        newListener.stateUpdateHandler = { [weak self, weak newListener] state in
            guard let newListener else { return }
            Task<Void, Never> {
                await self?.handleListenerState(state, listener: newListener)
            }
        }
        newListener.newConnectionHandler = { [weak self, weak newListener] newConnection in
            guard let newListener else { return }
            Task<Void, Never> {
                await self?.accept(newConnection, listener: newListener)
            }
        }

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                startContinuation = continuation
                newListener.start(queue: queue)
            }
        } onCancel: {
            Task<Void, Never> {
                await self.stop()
            }
        }
    }

    func waitForCallback(timeout: Duration) async throws -> URL {
        if let pendingCallbackURL {
            self.pendingCallbackURL = nil
            return pendingCallbackURL
        }

        guard listener != nil else {
            throw CancellationError()
        }

        timeoutTask = Task<Void, Never> { [weak self] in
            do {
                try await Task.sleep(for: timeout)
            } catch {
                return
            }
            await self?.timeOut()
        }

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                callbackContinuation = continuation
            }
        } onCancel: {
            Task<Void, Never> {
                await self.cancelCallbackWait()
            }
        }
    }

    func stop() {
        let currentListener = listener
        let currentConnection = connection

        listener = nil
        connection = nil
        redirectURL = nil
        requestBuffer.removeAll(keepingCapacity: false)
        pendingCallbackURL = nil
        timeoutTask?.cancel()
        timeoutTask = nil

        currentConnection?.cancel()
        currentListener?.cancel()
        resumeStart(throwing: CancellationError())
        resumeCallback(throwing: CancellationError())
    }

    private func handleListenerState(
        _ state: NWListener.State,
        listener stateListener: NWListener
    ) {
        guard listener === stateListener else { return }

        switch state {
        case .ready:
            guard let port = stateListener.port,
                  let callbackURL = Self.callbackURL(port: port) else {
                fail(with: AppError(code: .mcp(.authorizationCallbackListenerFailed)))
                return
            }
            redirectURL = callbackURL
            resumeStart(returning: callbackURL)

        case .waiting(let error), .failed(let error):
            fail(with: Self.listenerAppError(from: error))

        case .cancelled:
            listener = nil
            resumeStart(throwing: CancellationError())
            resumeCallback(throwing: CancellationError())

        case .setup:
            break

        @unknown default:
            break
        }
    }

    private func accept(
        _ newConnection: NWConnection,
        listener connectionListener: NWListener
    ) {
        guard listener === connectionListener, connection == nil else {
            newConnection.cancel()
            return
        }

        connection = newConnection
        requestBuffer.removeAll(keepingCapacity: true)
        newConnection.stateUpdateHandler = { [weak newConnection] state in
            guard case .failed = state else { return }
            newConnection?.cancel()
        }
        newConnection.start(queue: queue)
        receiveRequest(from: newConnection)
    }

    private func receiveRequest(from requestConnection: NWConnection) {
        requestConnection.receive(
            minimumIncompleteLength: 1,
            maximumLength: Self.maximumRequestSize
        ) { [weak self, weak requestConnection] data, _, isComplete, error in
            guard let requestConnection else { return }
            Task<Void, Never> {
                await self?.handleReceivedData(
                    data,
                    isComplete: isComplete,
                    error: error,
                    connection: requestConnection
                )
            }
        }
    }

    private func handleReceivedData(
        _ data: Data?,
        isComplete: Bool,
        error: NWError?,
        connection requestConnection: NWConnection
    ) {
        guard connection === requestConnection else { return }

        if let data {
            requestBuffer.append(data)
        }

        if requestBuffer.count > Self.maximumRequestSize {
            sendResponse(
                status: "413 Payload Too Large",
                body: "Request too large.",
                to: requestConnection
            )
            return
        }

        if requestBuffer.range(of: Data("\r\n\r\n".utf8)) != nil {
            handleRequest(requestBuffer, connection: requestConnection)
            return
        }

        if error != nil || isComplete {
            sendResponse(
                status: "400 Bad Request",
                body: "Invalid OAuth callback.",
                to: requestConnection
            )
            return
        }

        receiveRequest(from: requestConnection)
    }

    private func handleRequest(_ data: Data, connection requestConnection: NWConnection) {
        guard let redirectURL,
              let request = String(data: data, encoding: .utf8),
              let requestLine = request.components(separatedBy: "\r\n").first else {
            sendResponse(
                status: "400 Bad Request",
                body: "Invalid OAuth callback.",
                to: requestConnection
            )
            return
        }

        let fields = requestLine.split(separator: " ", maxSplits: 2).map(String.init)
        guard fields.count == 3,
              fields[0] == "GET",
              let callbackURL = URL(string: fields[1], relativeTo: redirectURL)?.absoluteURL,
              Self.isExpectedCallback(callbackURL, redirectURL: redirectURL) else {
            sendResponse(status: "404 Not Found", body: "OAuth callback not found.", to: requestConnection)
            return
        }

        finishCallback(with: callbackURL)
        sendResponse(
            status: "200 OK",
            body: "Authorization received. You can return to the app.",
            to: requestConnection
        )
    }

    private func sendResponse(
        status: String,
        body: String,
        to responseConnection: NWConnection
    ) {
        if connection === responseConnection {
            connection = nil
        }
        requestBuffer.removeAll(keepingCapacity: true)

        let bodyData = Data(body.utf8)
        let header = "HTTP/1.1 \(status)\r\n"
            + "Content-Type: text/plain; charset=utf-8\r\n"
            + "Content-Length: \(bodyData.count)\r\n"
            + "Connection: close\r\n\r\n"
        var response = Data(header.utf8)
        response.append(bodyData)

        responseConnection.send(content: response, completion: .contentProcessed { _ in
            responseConnection.cancel()
        })
    }

    private func finishCallback(with callbackURL: URL) {
        timeoutTask?.cancel()
        timeoutTask = nil

        if let continuation = callbackContinuation {
            callbackContinuation = nil
            continuation.resume(returning: callbackURL)
        } else {
            pendingCallbackURL = callbackURL
        }

        listener?.cancel()
        listener = nil
    }

    private func timeOut() {
        guard callbackContinuation != nil else { return }
        let error = AppError(code: .mcp(.authorizationCallbackTimedOut))
        resumeCallback(throwing: error)
        connection?.cancel()
        connection = nil
        listener?.cancel()
        listener = nil
        timeoutTask = nil
    }

    private func cancelCallbackWait() {
        resumeCallback(throwing: CancellationError())
        connection?.cancel()
        connection = nil
        listener?.cancel()
        listener = nil
        timeoutTask?.cancel()
        timeoutTask = nil
    }

    private func fail(with error: AppError) {
        resumeStart(throwing: error)
        resumeCallback(throwing: error)
        connection?.cancel()
        connection = nil
        listener?.cancel()
        listener = nil
        timeoutTask?.cancel()
        timeoutTask = nil
    }

    private func resumeStart(returning url: URL) {
        let continuation = startContinuation
        startContinuation = nil
        continuation?.resume(returning: url)
    }

    private func resumeStart(throwing error: any Error) {
        let continuation = startContinuation
        startContinuation = nil
        continuation?.resume(throwing: error)
    }

    private func resumeCallback(throwing error: any Error) {
        let continuation = callbackContinuation
        callbackContinuation = nil
        continuation?.resume(throwing: error)
    }

    private static func callbackURL(port: NWEndpoint.Port) -> URL? {
        var components = URLComponents()
        components.scheme = "http"
        components.host = "127.0.0.1"
        components.port = Int(port.rawValue)
        components.path = callbackPath
        return components.url
    }

    private static func isExpectedCallback(_ url: URL, redirectURL: URL) -> Bool {
        url.scheme == redirectURL.scheme
            && url.host == redirectURL.host
            && url.port == redirectURL.port
            && url.path == redirectURL.path
    }

    private static func listenerAppError(from error: any Error) -> AppError {
        var appError = AppError.from(error)
        appError.code = .mcp(.authorizationCallbackListenerFailed)
        return appError
    }
}
#endif
