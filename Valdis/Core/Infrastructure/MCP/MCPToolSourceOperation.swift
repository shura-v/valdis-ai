import Foundation
import MCP

enum MCPToolSourceOperation {
    static func inspect(
        _ descriptor: MCPToolSourceDescriptor,
        authorizer: (any HTTPClientAuthorizer)? = nil
    ) async throws -> [Tool] {
        let connection = makeConnection(
            descriptor: descriptor,
            authorizer: authorizer
        )
        return try await connection.loadTools(serverName: descriptor.serverName)
    }

    static func call(
        _ descriptor: MCPToolSourceDescriptor,
        toolName: String,
        arguments: [String: Value],
        authorizer: (any HTTPClientAuthorizer)? = nil
    ) async throws -> CallTool.Result {
        let connection = makeConnection(
            descriptor: descriptor,
            authorizer: authorizer
        )
        return try await connection.callTool(
            serverName: descriptor.serverName,
            toolName: toolName,
            arguments: arguments
        )
    }

    private static func makeConnection(
        descriptor: MCPToolSourceDescriptor,
        authorizer: (any HTTPClientAuthorizer)?
    ) -> MCPToolSourceConnection {
        let config = descriptor.config
        let transport = config.makeHTTPClientTransport(
            authorizer: config.hasStaticAuthorizationHeader ? nil : authorizer
        )
        return MCPToolSourceConnection(client: makeClient(), transport: transport)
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
    private var cleanupTask: Task<Void, Never>?

    init(client: Client, transport: any Transport) {
        self.client = client
        self.transport = transport
    }

    func loadTools(serverName: String) async throws -> [Tool] {
        try await withSession(serverName: serverName, operationCode: .mcp(.toolsListFailed)) {
            try await self.loadAllTools()
        }
    }

    func callTool(
        serverName: String,
        toolName: String,
        arguments: [String: Value]
    ) async throws -> CallTool.Result {
        try await withSession(serverName: serverName, operationCode: .mcp(.toolCallFailed)) {
            let response = try await self.client.callTool(name: toolName, arguments: arguments)
            return CallTool.Result(content: response.content, isError: response.isError)
        }
    }

    /// Connects, runs one operation, and disconnects on success, failure, and cancellation.
    private func withSession<Output: Sendable>(
        serverName: String,
        operationCode: AppErrorCode,
        _ operation: @Sendable () async throws -> Output
    ) async throws -> Output {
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

                let output: Output
                do {
                    output = try await operation()
                } catch {
                    throw appError(
                        from: error,
                        defaultCode: operationCode,
                        serverName: serverName
                    )
                }

                try Task.checkCancellation()
                await cleanup()
                try Task.checkCancellation()
                return output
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
            task = Task<Void, Never> {
                await client.disconnect()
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
