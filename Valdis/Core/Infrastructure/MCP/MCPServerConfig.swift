import Foundation

struct MCPConfig: Equatable, Sendable {
    var servers: [String: MCPServerConfig] = [:]
}

enum MCPServerConfig: Equatable, Sendable {
    case local(MCPLocalServerConfig)
    case remote(MCPRemoteServerConfig)
}

struct MCPLocalServerConfig: Equatable, Sendable {
    var command: String
    var args: [String] = []
    var env: [String: String] = [:]
}

struct MCPRemoteServerConfig: Equatable, Sendable {
    var url: URL
    var headers: [String: String] = [:]
}
