import Foundation
import MCP

enum MCPToolSourceOperation {
    static func inspect(
        _ descriptor: MCPToolSourceDescriptor,
        authorizer: (any HTTPClientAuthorizer)? = nil
    ) async throws -> [Tool] {
        let connection = try await makeConnection(
            descriptor: descriptor,
            authorizer: authorizer
        )
        return try await connection.loadTools(serverName: descriptor.serverName)
    }

    private static func makeConnection(
        descriptor: MCPToolSourceDescriptor,
        authorizer: (any HTTPClientAuthorizer)?
    ) async throws -> MCPToolSourceConnection {
        try validatePlatformSupport(descriptor)
        let client = makeClient()

        switch descriptor.config {
        case .local(let localConfig):
            #if os(macOS)
            let process = try await MCPStdioProcess.launch(config: localConfig)
            return MCPToolSourceConnection(
                client: client,
                transport: process.transport,
                terminateProcess: {
                    await process.terminate()
                }
            )
            #else
            _ = localConfig
            throw AppError(
                code: .mcp(.stdioUnsupportedPlatform),
                details: AppErrorDetails(["server": descriptor.serverName])
            )
            #endif

        case .remote(let remoteConfig):
            let transport = remoteConfig.makeHTTPClientTransport(
                authorizer: remoteConfig.hasStaticAuthorizationHeader ? nil : authorizer
            )
            return MCPToolSourceConnection(
                client: client,
                transport: transport,
                terminateProcess: {}
            )
        }
    }

    static func validatePlatformSupport(
        _ descriptor: MCPToolSourceDescriptor
    ) throws {
        #if os(iOS)
        guard case .remote = descriptor.config else {
            throw AppError(
                code: .mcp(.stdioUnsupportedPlatform),
                details: AppErrorDetails(["server": descriptor.serverName])
            )
        }
        #else
        _ = descriptor
        #endif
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

actor MCPToolSourceConnection {
    private let client: Client
    private let transport: any Transport
    private let terminateProcess: @Sendable () async -> Void
    private var cleanupTask: Task<Void, Never>?

    init(
        client: Client,
        transport: any Transport,
        terminateProcess: @escaping @Sendable () async -> Void
    ) {
        self.client = client
        self.transport = transport
        self.terminateProcess = terminateProcess
    }

    func loadTools(serverName: String) async throws -> [Tool] {
        try await withTaskCancellationHandler {
            do {
                try Task.checkCancellation()
                do {
                    _ = try await client.connect(transport: transport)
                } catch {
                    throw appError(
                        from: error,
                        defaultCode: .mcp(.initializationFailed),
                        serverName: serverName
                    )
                }

                let tools: [Tool]
                do {
                    tools = try await loadAllTools()
                } catch {
                    throw appError(
                        from: error,
                        defaultCode: .mcp(.toolsListFailed),
                        serverName: serverName
                    )
                }

                try Task.checkCancellation()
                await cleanup()
                try Task.checkCancellation()
                return tools
            } catch {
                await cleanup()
                if Task.isCancelled {
                    throw AppError.from(CancellationError())
                }
                throw error
            }
        } onCancel: {
            Task<Void, Never> {
                await self.cleanup()
            }
        }
    }

    private func loadAllTools() async throws -> [Tool] {
        var tools: [Tool] = []
        var cursor: String?

        repeat {
            try Task.checkCancellation()
            let page = try await client.listTools(cursor: cursor)
            tools.append(contentsOf: page.tools)
            cursor = page.nextCursor
        } while cursor != nil

        return tools
    }

    private func cleanup() async {
        let task: Task<Void, Never>
        if let cleanupTask {
            task = cleanupTask
        } else {
            let client = self.client
            let terminateProcess = self.terminateProcess
            task = Task<Void, Never> {
                await client.disconnect()
                await terminateProcess()
            }
            cleanupTask = task
        }
        await task.value
    }

    private func appError(
        from error: any Error,
        defaultCode: AppErrorCode,
        serverName: String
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
}
