#if os(macOS)
import Foundation
import MCP

actor MCPServerSession {
    struct Snapshot: Equatable, Sendable {
        let initialization: Initialize.Result
        let tools: [Tool]
    }

    nonisolated let serverName: String

    private let client: Client
    private let transport: any Transport
    private let localProcess: MCPStdioProcess?
    private var currentSnapshot: Snapshot?
    private var cleanupTask: Task<Void, Never>?

    private init(
        serverName: String,
        client: Client,
        transport: any Transport,
        localProcess: MCPStdioProcess?
    ) {
        self.serverName = serverName
        self.client = client
        self.transport = transport
        self.localProcess = localProcess
    }

    static func connect(
        serverName: String,
        config: MCPServerConfig,
        executableLocator: DefaultExecutableLocator = DefaultExecutableLocator(),
        urlSessionConfiguration: URLSessionConfiguration = .default,
        httpAuthorizer: (any HTTPClientAuthorizer)? = nil
    ) async throws -> MCPServerSession {
        let client = makeClient()

        switch config {
        case .local(let localConfig):
            let process = try await MCPStdioProcess.launch(
                config: localConfig,
                executableLocator: executableLocator
            )
            return try await connect(
                serverName: serverName,
                client: client,
                transport: process.transport,
                localProcess: process
            )

        case .remote(let remoteConfig):
            let authorizer = remoteConfig.hasStaticAuthorizationHeader
                ? nil
                : httpAuthorizer
            let transport = remoteConfig.makeHTTPClientTransport(
                configuration: urlSessionConfiguration,
                authorizer: authorizer
            )
            return try await connect(
                serverName: serverName,
                client: client,
                transport: transport
            )
        }
    }

    static func connect(
        serverName: String,
        client: Client,
        transport: any Transport,
        localProcess: MCPStdioProcess? = nil
    ) async throws -> MCPServerSession {
        let session = MCPServerSession(
            serverName: serverName,
            client: client,
            transport: transport,
            localProcess: localProcess
        )
        do {
            try await withTaskCancellationHandler {
                try Task.checkCancellation()
                try await session.start()
            } onCancel: {
                Task<Void, Never> {
                    await session.disconnect()
                }
            }
            try Task.checkCancellation()
        } catch {
            let reportedError: any Error
            if Task.isCancelled {
                reportedError = AppError.from(CancellationError())
            } else {
                reportedError = error
            }
            await session.disconnect()
            throw reportedError
        }
        return session
    }

    func snapshot() -> Snapshot? {
        currentSnapshot
    }

    func disconnect() async {
        let task: Task<Void, Never>
        if let cleanupTask {
            task = cleanupTask
        } else {
            let client = self.client
            let localProcess = self.localProcess
            currentSnapshot = nil
            task = Task<Void, Never> {
                await client.disconnect()
                await localProcess?.terminate()
            }
            cleanupTask = task
        }
        await task.value
    }

    private func start() async throws {
        let initialization: Initialize.Result
        do {
            initialization = try await client.connect(transport: transport)
        } catch {
            throw appError(from: error, defaultCode: .mcp(.initializationFailed))
        }

        do {
            let tools = try await Self.loadAllTools(client: client)
            currentSnapshot = Snapshot(
                initialization: initialization,
                tools: tools
            )
        } catch {
            throw appError(from: error, defaultCode: .mcp(.toolsListFailed))
        }
    }

    private static func loadAllTools(client: Client) async throws -> [Tool] {
        var tools: [Tool] = []
        var cursor: String?

        repeat {
            let page = try await client.listTools(cursor: cursor)
            tools.append(contentsOf: page.tools)
            cursor = page.nextCursor
        } while cursor != nil

        return tools
    }

    private func appError(
        from error: any Error,
        defaultCode: AppErrorCode
    ) -> AppError {
        var appError = AppError.from(error)
        var details = appError.details?.entries ?? [:]
        details["server"] = serverName
        if appError.code == .unknown {
            appError.code = defaultCode
        }
        appError.details = AppErrorDetails(details)
        return appError
    }

    private static func makeClient() -> Client {
        let bundle = Bundle.main
        let name = bundle.bundleIdentifier ?? "mcp-client"
        let version = bundle.object(
            forInfoDictionaryKey: "CFBundleShortVersionString"
        ) as? String ?? "0"
        return Client(
            name: name,
            version: version,
            configuration: .strict
        )
    }
}

private extension MCPRemoteServerConfig {
    var hasStaticAuthorizationHeader: Bool {
        headers.keys.contains {
            $0.caseInsensitiveCompare("Authorization") == .orderedSame
        }
    }
}
#endif
