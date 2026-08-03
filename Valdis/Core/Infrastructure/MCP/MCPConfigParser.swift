import Foundation

enum MCPConfigParser {
    static func parseConfigFile(at fileURL: URL) throws -> MCPConfig {
        let contents = try MCPConfigFileStore.readContents(at: fileURL)
        return try parse(contents: contents, fileURL: fileURL)
    }

    static func parse(contents: String, fileURL: URL) throws -> MCPConfig {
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

        return try MCPConfigValidator.validate(servers: servers, fileURL: fileURL)
    }
}
