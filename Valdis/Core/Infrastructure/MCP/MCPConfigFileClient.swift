import Dependencies
import Foundation
#if os(macOS)
import AppKit
#endif

struct MCPConfigFileSnapshot: Sendable, Equatable {
    let fileURL: URL
    let config: MCPConfig

    init(fileURL: URL, config: MCPConfig = MCPConfig()) {
        self.fileURL = fileURL
        self.config = config
    }
}

struct MCPConfigFileClient: Sendable {
    var reload: @Sendable () async throws -> MCPConfigFileSnapshot
    var openInDefaultEditor: @Sendable () async throws -> Void
}

extension MCPConfigFileClient {
    static let live = MCPConfigFileClient(
        reload: {
            let fileURL = try MCPConfigFileStore.ensureConfigFile()
            let config = try MCPConfigParser.parseConfigFile(at: fileURL)
            return MCPConfigFileSnapshot(fileURL: fileURL, config: config)
        },
        openInDefaultEditor: {
            let fileURL = try MCPConfigFileStore.ensureConfigFile()
            #if os(macOS)
            guard NSWorkspace.shared.open(fileURL) else {
                throw MCPConfigError.openFailed(fileURL)
            }
            #else
            _ = fileURL
            throw MCPConfigError.unsupportedPlatform
            #endif
        }
    )

    static let noop = MCPConfigFileClient(
        reload: {
            MCPConfigFileSnapshot(
                fileURL: URL(fileURLWithPath: "/tmp/mcp.json", isDirectory: false)
            )
        },
        openInDefaultEditor: {}
    )
}

private enum MCPConfigFileClientKey: DependencyKey {
    static let liveValue = MCPConfigFileClient.live
    static let testValue = MCPConfigFileClient.noop
    static let previewValue = MCPConfigFileClient.noop
}

extension DependencyValues {
    var mcpConfigFileClient: MCPConfigFileClient {
        get { self[MCPConfigFileClientKey.self] }
        set { self[MCPConfigFileClientKey.self] = newValue }
    }
}

enum MCPConfigFileStore {
    private static let defaultContents = """
    {
      "mcpServers": {}
    }

    """

    static func configFileURL(fileManager: FileManager = .default) throws -> URL {
        try AppStoragePaths.mcpConfigFileURL(fileManager: fileManager)
    }

    @discardableResult
    static func ensureConfigFile(fileManager: FileManager = .default) throws -> URL {
        let fileURL = try configFileURL(fileManager: fileManager)
        guard fileManager.fileExists(atPath: fileURL.path) == false else {
            return fileURL
        }

        do {
            try defaultContents.write(to: fileURL, atomically: true, encoding: .utf8)
            return fileURL
        } catch {
            throw MCPConfigError.writeFailed(fileURL, error)
        }
    }

    static func readContents(at fileURL: URL) throws -> String {
        let data: Data
        do {
            data = try Data(contentsOf: fileURL)
        } catch {
            throw MCPConfigError.readFailed(fileURL, error)
        }

        guard let contents = String(data: data, encoding: .utf8) else {
            throw MCPConfigError.invalidEncoding(fileURL)
        }

        return contents
    }
}

enum MCPConfigValidator {
    static func validate(
        servers: [String: Any],
        fileURL: URL
    ) throws -> MCPConfig {
        var config = MCPConfig()

        for (serverName, serverValue) in servers {
            guard let server = serverValue as? [String: Any] else {
                throw MCPConfigError.invalidServerEntry(fileURL, serverName: serverName)
            }

            let hasCommand = server.keys.contains("command")
            let hasURL = server.keys.contains("url")
            guard hasCommand || hasURL else {
                throw MCPConfigError.missingTransport(fileURL, serverName: serverName)
            }
            guard hasCommand != hasURL else {
                throw MCPConfigError.conflictingTransports(fileURL, serverName: serverName)
            }

            if hasCommand {
                config.servers[serverName] = .local(
                    try validateLocalServer(server, fileURL: fileURL, serverName: serverName)
                )
            } else {
                config.servers[serverName] = .remote(
                    try validateRemoteServer(server, fileURL: fileURL, serverName: serverName)
                )
            }
        }

        return config
    }

    private static func validateLocalServer(
        _ server: [String: Any],
        fileURL: URL,
        serverName: String
    ) throws -> MCPLocalServerConfig {
        guard let command = server["command"] as? String,
            command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
        else {
            throw MCPConfigError.invalidCommandValue(fileURL, serverName: serverName)
        }

        let args: [String]
        if let argsValue = server["args"] {
            guard let parsedArgs = argsValue as? [String] else {
                throw MCPConfigError.invalidArgsValue(fileURL, serverName: serverName)
            }
            args = parsedArgs
        } else {
            args = []
        }

        let env: [String: String]
        if let envValue = server["env"] {
            guard let parsedEnv = envValue as? [String: String] else {
                throw MCPConfigError.invalidEnvValue(fileURL, serverName: serverName)
            }
            env = parsedEnv
        } else {
            env = [:]
        }

        return MCPLocalServerConfig(command: command, args: args, env: env)
    }

    private static func validateRemoteServer(
        _ server: [String: Any],
        fileURL: URL,
        serverName: String
    ) throws -> MCPRemoteServerConfig {
        guard let urlValue = server["url"] as? String,
            let url = URL(string: urlValue),
            let scheme = url.scheme?.lowercased(),
            ["http", "https"].contains(scheme),
            url.host != nil
        else {
            throw MCPConfigError.invalidURLValue(fileURL, serverName: serverName)
        }

        let headers: [String: String]
        if let headersValue = server["headers"] {
            guard let parsedHeaders = headersValue as? [String: String] else {
                throw MCPConfigError.invalidHeadersValue(fileURL, serverName: serverName)
            }
            headers = parsedHeaders
        } else {
            headers = [:]
        }

        return MCPRemoteServerConfig(url: url, headers: headers)
    }
}

enum MCPConfigError: Error, AppErrorConvertible {
    case unsupportedPlatform
    case openFailed(URL)
    case readFailed(URL, Error)
    case writeFailed(URL, Error)
    case invalidEncoding(URL)
    case invalidJSON(URL, Error)
    case invalidRootObject(URL)
    case missingMCPServers(URL)
    case invalidMCPServersValue(URL)
    case invalidServerEntry(URL, serverName: String)
    case missingTransport(URL, serverName: String)
    case conflictingTransports(URL, serverName: String)
    case invalidCommandValue(URL, serverName: String)
    case invalidArgsValue(URL, serverName: String)
    case invalidEnvValue(URL, serverName: String)
    case invalidURLValue(URL, serverName: String)
    case invalidHeadersValue(URL, serverName: String)

    var appError: AppError {
        switch self {
        case .unsupportedPlatform:
            return AppError(code: .mcp(.unsupportedPlatform))
        case let .openFailed(fileURL):
            return AppError(
                code: .mcp(.openFailed),
                details: AppErrorDetails(["path": fileURL.path])
            )
        case let .readFailed(fileURL, error):
            var appError = AppError.from(error)
            appError.code = .mcp(.readFailed)
            appError.details = AppErrorDetails(["path": fileURL.path])
            return appError
        case let .writeFailed(fileURL, error):
            var appError = AppError.from(error)
            appError.code = .mcp(.writeFailed)
            appError.details = AppErrorDetails(["path": fileURL.path])
            return appError
        case let .invalidEncoding(fileURL):
            return AppError(
                code: .mcp(.invalidEncoding),
                details: AppErrorDetails(["path": fileURL.path])
            )
        case let .invalidJSON(fileURL, error):
            var appError = AppError.from(error)
            appError.code = .mcp(.invalidJSON)
            appError.details = AppErrorDetails(["path": fileURL.path])
            return appError
        case let .invalidRootObject(fileURL):
            return AppError(
                code: .mcp(.invalidRootObject),
                details: AppErrorDetails(["path": fileURL.path])
            )
        case let .missingMCPServers(fileURL):
            return AppError(
                code: .mcp(.missingServers),
                details: AppErrorDetails(["path": fileURL.path])
            )
        case let .invalidMCPServersValue(fileURL):
            return AppError(
                code: .mcp(.invalidServersValue),
                details: AppErrorDetails(["path": fileURL.path])
            )
        case let .invalidServerEntry(fileURL, serverName):
            return AppError(
                code: .mcp(.invalidServerEntry),
                details: AppErrorDetails([
                    "path": fileURL.path,
                    "server": serverName
                ])
            )
        case let .missingTransport(fileURL, serverName):
            return AppError(
                code: .mcp(.missingTransport),
                details: AppErrorDetails([
                    "path": fileURL.path,
                    "server": serverName
                ])
            )
        case let .conflictingTransports(fileURL, serverName):
            return AppError(
                code: .mcp(.conflictingTransports),
                details: AppErrorDetails([
                    "path": fileURL.path,
                    "server": serverName
                ])
            )
        case let .invalidCommandValue(fileURL, serverName):
            return AppError(
                code: .mcp(.invalidCommandValue),
                details: AppErrorDetails([
                    "path": fileURL.path,
                    "server": serverName
                ])
            )
        case let .invalidArgsValue(fileURL, serverName):
            return AppError(
                code: .mcp(.invalidArgsValue),
                details: AppErrorDetails([
                    "path": fileURL.path,
                    "server": serverName
                ])
            )
        case let .invalidEnvValue(fileURL, serverName):
            return AppError(
                code: .mcp(.invalidEnvValue),
                details: AppErrorDetails([
                    "path": fileURL.path,
                    "server": serverName
                ])
            )
        case let .invalidURLValue(fileURL, serverName):
            return AppError(
                code: .mcp(.invalidURLValue),
                details: AppErrorDetails([
                    "path": fileURL.path,
                    "server": serverName
                ])
            )
        case let .invalidHeadersValue(fileURL, serverName):
            return AppError(
                code: .mcp(.invalidHeadersValue),
                details: AppErrorDetails([
                    "path": fileURL.path,
                    "server": serverName
                ])
            )
        }
    }

}
