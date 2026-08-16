import Foundation
import MCP
import Synchronization

struct MCPAuthorizationSourceKey: Equatable, Sendable {
    let serverName: String
    let remoteConfig: MCPRemoteServerConfig

    init?(_ descriptor: MCPToolSourceDescriptor) {
        guard case .remote(let remoteConfig) = descriptor.config,
            remoteConfig.hasStaticAuthorizationHeader == false
        else {
            return nil
        }
        self.serverName = descriptor.serverName
        self.remoteConfig = remoteConfig
    }
}

enum MCPAuthorizationInteraction: Equatable, Sendable {
    case nonInteractive
    case interactive
}

enum MCPAuthorizationAttemptResult<Value: Sendable>: Sendable {
    case completed(Value, usedAuthorization: Bool)
    case authorizationRequired
}

private struct MCPAuthorizationRequiredError: Error, Sendable {}

final class MCPAuthorizationFlowDelegate: OAuthAuthorizationDelegate, @unchecked Sendable {
    private let webAuthenticationClient: MCPWebAuthenticationClient
    private let interaction = Mutex(MCPAuthorizationInteraction.nonInteractive)

    init(webAuthenticationClient: MCPWebAuthenticationClient) {
        self.webAuthenticationClient = webAuthenticationClient
    }

    func setInteraction(_ interaction: MCPAuthorizationInteraction) {
        self.interaction.withLock { $0 = interaction }
    }

    func presentAuthorizationURL(_ url: URL) async throws -> URL {
        let interaction = interaction.withLock { $0 }

        guard interaction == .interactive else {
            throw MCPAuthorizationRequiredError()
        }
        return try await webAuthenticationClient.authenticate(url)
    }
}

final class MCPAuthorizationAttemptAuthorizer: HTTPClientAuthorizer, @unchecked Sendable {
    private enum Outcome: Sendable {
        case none
        case authorizationRequired
        case failed(AppError)
    }

    private struct State: Sendable {
        var outcome = Outcome.none
        var usedAuthorization = false
    }

    private let authorizer: (any HTTPClientAuthorizer)?
    private let challengeParser = DefaultOAuthWWWAuthenticateParser()
    private let state = Mutex(State())

    init(authorizer: (any HTTPClientAuthorizer)?) {
        self.authorizer = authorizer
    }

    var maxAuthorizationAttempts: Int {
        authorizer?.maxAuthorizationAttempts ?? 1
    }

    func validateEndpointSecurity(for endpoint: URL) throws {
        do {
            try authorizer?.validateEndpointSecurity(for: endpoint)
        } catch {
            record(.failed(authorizationAppError(from: error)))
            throw error
        }
    }

    func authorizationHeader(for endpoint: URL) -> String? {
        let header = authorizer?.authorizationHeader(for: endpoint)
        if header != nil {
            state.withLock { $0.usedAuthorization = true }
        }
        return header
    }

    func handleChallenge(
        statusCode: Int,
        headers: [String: String],
        endpoint: URL,
        operationKey: String?,
        session: URLSession
    ) async throws -> Bool {
        guard let authorizer else {
            if statusCode == 401 || isInsufficientScope(statusCode: statusCode, headers: headers) {
                record(.authorizationRequired)
            }
            return false
        }

        do {
            return try await authorizer.handleChallenge(
                statusCode: statusCode,
                headers: headers,
                endpoint: endpoint,
                operationKey: operationKey,
                session: session
            )
        } catch is MCPAuthorizationRequiredError {
            record(.authorizationRequired)
            throw MCPAuthorizationRequiredError()
        } catch {
            record(.failed(authorizationAppError(from: error)))
            throw error
        }
    }

    func prepareAuthorization(for endpoint: URL, session: URLSession) async throws {
        do {
            try await authorizer?.prepareAuthorization(for: endpoint, session: session)
        } catch is MCPAuthorizationRequiredError {
            record(.authorizationRequired)
            throw MCPAuthorizationRequiredError()
        } catch {
            record(.failed(authorizationAppError(from: error)))
            throw error
        }
    }

    func perform<Value: Sendable>(
        _ operation: @Sendable (any HTTPClientAuthorizer) async throws -> Value
    ) async throws -> MCPAuthorizationAttemptResult<Value> {
        do {
            let value = try await operation(self)
            let usedAuthorization = state.withLock { $0.usedAuthorization }
            return .completed(value, usedAuthorization: usedAuthorization)
        } catch {
            let outcome = state.withLock { $0.outcome }

            switch outcome {
            case .none:
                throw error
            case .authorizationRequired:
                return .authorizationRequired
            case .failed(let appError):
                throw appError
            }
        }
    }

    private func isInsufficientScope(
        statusCode: Int,
        headers: [String: String]
    ) -> Bool {
        guard statusCode == 403 else { return false }
        return challengeParser.parseBearer(from: headers)?.error?.lowercased()
            == "insufficient_scope"
    }

    private func record(_ outcome: Outcome) {
        state.withLock { $0.outcome = outcome }
    }

    private func authorizationAppError(from error: any Error) -> AppError {
        if let appError = error as? AppError {
            return appError
        }

        let appError = AppError.from(error)
        if let authorizationError = error as? OAuthAuthorizationError {
            switch authorizationError {
            case .authorizationResponseRedirectMismatch:
                return AppError(code: .mcp(.authorizationCallbackMismatch))
            case .authorizationResponseMissingState,
                .authorizationResponseStateMismatch,
                .authorizationResponseMissingCode:
                return AppError(code: .mcp(.authorizationCallbackMismatch))
            default:
                return appError
            }
        }
        return appError
    }
}

actor MCPAuthorizationContext {
    typealias AuthorizerFactory = @Sendable (
        any OAuthAuthorizationDelegate,
        any TokenStorage
    ) -> any HTTPClientAuthorizer

    static let redirectURI = MCPWebAuthenticationCallback.redirectURI

    private let authorizer: any HTTPClientAuthorizer
    private let authorizationDelegate: MCPAuthorizationFlowDelegate
    private let tokenStorage: MCPAuthorizationTokenStorage
    private var isOperationInFlight = false
    private var operationWaiters: [CheckedContinuation<Void, Never>] = []

    init(
        webAuthenticationClient: MCPWebAuthenticationClient,
        tokenStorage: MCPAuthorizationTokenStorage = MCPAuthorizationTokenStorage(),
        makeAuthorizer: AuthorizerFactory = MCPAuthorizationContext.makeAuthorizer
    ) {
        let authorizationDelegate = MCPAuthorizationFlowDelegate(
            webAuthenticationClient: webAuthenticationClient
        )
        self.authorizationDelegate = authorizationDelegate
        self.tokenStorage = tokenStorage
        self.authorizer = makeAuthorizer(authorizationDelegate, tokenStorage)
    }

    func perform<Value: Sendable>(
        interaction: MCPAuthorizationInteraction,
        _ operation: @Sendable (any HTTPClientAuthorizer) async throws -> Value
    ) async throws -> MCPAuthorizationAttemptResult<Value> {
        await acquireOperation()
        defer { releaseOperation() }

        try Task.checkCancellation()
        authorizationDelegate.setInteraction(interaction)
        defer { authorizationDelegate.setInteraction(.nonInteractive) }

        let attempt = MCPAuthorizationAttemptAuthorizer(authorizer: authorizer)
        return try await attempt.perform(operation)
    }

    func invalidate() async {
        await acquireOperation()
        defer { releaseOperation() }

        authorizationDelegate.setInteraction(.nonInteractive)
        tokenStorage.invalidate()
    }

    private func acquireOperation() async {
        guard isOperationInFlight else {
            isOperationInFlight = true
            return
        }

        await withCheckedContinuation { continuation in
            operationWaiters.append(continuation)
        }
    }

    private func releaseOperation() {
        guard operationWaiters.isEmpty == false else {
            isOperationInFlight = false
            return
        }

        operationWaiters.removeFirst().resume()
    }

    private nonisolated static func makeAuthorizer(
        authorizationDelegate: any OAuthAuthorizationDelegate,
        tokenStorage: any TokenStorage
    ) -> any HTTPClientAuthorizer {
        OAuthAuthorizer(
            configuration: OAuthConfiguration(
                grantType: .authorizationCode,
                authentication: .none(clientID: ""),
                authorizationRedirectURI: redirectURI,
                clientName: Bundle.main.bundleIdentifier ?? "mcp-client",
                authorizationDelegate: authorizationDelegate
            ),
            tokenStorage: tokenStorage
        )
    }
}

actor MCPAuthorizationRegistry {
    typealias ContextFactory = @Sendable (MCPAuthorizationSourceKey) -> MCPAuthorizationContext

    private struct Entry: Sendable {
        let key: MCPAuthorizationSourceKey
        let context: MCPAuthorizationContext
    }

    private let makeContext: ContextFactory
    private var entries: [String: Entry] = [:]

    init(makeContext: @escaping ContextFactory) {
        self.makeContext = makeContext
    }

    func existingContext(
        for descriptor: MCPToolSourceDescriptor
    ) -> MCPAuthorizationContext? {
        guard let key = MCPAuthorizationSourceKey(descriptor),
            let entry = entries[key.serverName],
            entry.key == key
        else {
            return nil
        }
        return entry.context
    }

    func context(
        for descriptor: MCPToolSourceDescriptor
    ) -> MCPAuthorizationContext? {
        guard let key = MCPAuthorizationSourceKey(descriptor) else { return nil }
        if let entry = entries[key.serverName] {
            return entry.key == key ? entry.context : nil
        }

        let context = makeContext(key)
        entries[key.serverName] = Entry(key: key, context: context)
        return context
    }

    func signOut(for descriptor: MCPToolSourceDescriptor) async {
        guard let key = MCPAuthorizationSourceKey(descriptor),
            let entry = entries[key.serverName],
            entry.key == key
        else {
            return
        }

        entries[key.serverName] = nil
        await entry.context.invalidate()
    }

    /// Reconciles authorization state after a successful local configuration reload.
    /// Runtime selection does not call this operation.
    func reconcile(
        successfullyLoadedDescriptors descriptors: [MCPToolSourceDescriptor]
    ) async {
        var loadedKeys: [String: MCPAuthorizationSourceKey] = [:]
        for descriptor in descriptors {
            guard let key = MCPAuthorizationSourceKey(descriptor) else { continue }
            loadedKeys[key.serverName] = key
        }

        let removedEntries = entries.filter { serverName, entry in
            loadedKeys[serverName] != entry.key
        }
        entries = entries.filter { serverName, entry in
            loadedKeys[serverName] == entry.key
        }

        for entry in removedEntries.values {
            await entry.context.invalidate()
        }
    }
}
