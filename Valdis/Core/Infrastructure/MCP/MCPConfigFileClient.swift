import Dependencies
import Foundation
#if os(macOS)
import AppKit
#endif

struct MCPConfigFileSnapshot: Sendable, Equatable {
    let fileURL: URL
}

struct MCPConfigFileClient: Sendable {
    var reload: @Sendable () async throws -> MCPConfigFileSnapshot
    var openInDefaultEditor: @Sendable () async throws -> Void
}

extension MCPConfigFileClient {
    static let live = MCPConfigFileClient(
        reload: {
            let fileURL = try MCPConfigFileStore.ensureConfigFile()
            try MCPConfigValidator.validateConfigFile(at: fileURL)
            return MCPConfigFileSnapshot(fileURL: fileURL)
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

    static func readContents(fileManager: FileManager = .default) throws -> String {
        let fileURL = try ensureConfigFile(fileManager: fileManager)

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
    static func validateConfigFile(
        at fileURL: URL,
        fileManager: FileManager = .default
    ) throws {
        let contents = try MCPConfigFileStore.readContents(fileManager: fileManager)
        try validate(contents: contents, fileURL: fileURL)
    }

    static func validate(contents: String, fileURL: URL) throws {
        guard let data = contents.data(using: .utf8) else {
            throw MCPConfigError.invalidEncoding(fileURL)
        }

        let object: Any
        do {
            object = try JSONSerialization.jsonObject(with: data)
        } catch {
            throw MCPConfigError.invalidJSON(fileURL, error)
        }

        guard let root = object as? [String: Any] else {
            throw MCPConfigError.invalidRootObject(fileURL)
        }

        guard let mcpServers = root["mcpServers"] else {
            throw MCPConfigError.missingMCPServers(fileURL)
        }

        guard let servers = mcpServers as? [String: Any] else {
            throw MCPConfigError.invalidMCPServersValue(fileURL)
        }

        try validateServers(servers, fileURL: fileURL)
    }

    private static func validateServers(
        _ servers: [String: Any],
        fileURL: URL
    ) throws {
        for (serverName, serverValue) in servers {
            guard let server = serverValue as? [String: Any] else {
                throw MCPConfigError.invalidServerEntry(fileURL, serverName: serverName)
            }

            guard let commandValue = server["command"] else {
                throw MCPConfigError.missingCommand(fileURL, serverName: serverName)
            }

            guard let command = commandValue as? String,
                command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
            else {
                throw MCPConfigError.invalidCommandValue(fileURL, serverName: serverName)
            }

            if let argsValue = server["args"] {
                guard let args = argsValue as? [Any], args.allSatisfy({ $0 is String }) else {
                    throw MCPConfigError.invalidArgsValue(fileURL, serverName: serverName)
                }
            }

            if let envValue = server["env"] {
                guard let env = envValue as? [String: Any], env.values.allSatisfy({ $0 is String }) else {
                    throw MCPConfigError.invalidEnvValue(fileURL, serverName: serverName)
                }
            }
        }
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
    case missingCommand(URL, serverName: String)
    case invalidCommandValue(URL, serverName: String)
    case invalidArgsValue(URL, serverName: String)
    case invalidEnvValue(URL, serverName: String)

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
        case let .missingCommand(fileURL, serverName):
            return AppError(
                code: .mcp(.missingCommand),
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
        }
    }

}
