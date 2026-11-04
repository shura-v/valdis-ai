import Foundation

struct MCPConfig: Equatable, Sendable {
    var servers: [String: MCPRemoteServerConfig] = [:]
}

struct MCPRemoteServerConfig: Equatable, Sendable {
    var url: URL
    var headers: [String: String] = [:]
}
