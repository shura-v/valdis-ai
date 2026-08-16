import Foundation
import MCP

struct MCPToolSourceDescriptor: Equatable, Sendable {
    let serverName: String
    let config: MCPServerConfig
}

enum MCPToolSourceAccess: Equatable, Sendable {
    case `public`
    case signedIn
}

enum MCPToolSourceInspection: Equatable, Sendable {
    case ready(tools: [Tool], access: MCPToolSourceAccess)
    case authorizationRequired
}

enum MCPToolSourceRowState: Equatable, Sendable {
    case loading
    case ready(tools: [Tool], access: MCPToolSourceAccess)
    case notAuthorized
    case failed(AppError)
}

struct MCPToolSourceRow: Equatable, Sendable {
    let descriptor: MCPToolSourceDescriptor
    let inspectionID: UUID
    var state: MCPToolSourceRowState

    init(
        inspecting descriptor: MCPToolSourceDescriptor,
        inspectionID: UUID = UUID()
    ) {
        self.descriptor = descriptor
        self.inspectionID = inspectionID
        self.state = .loading
    }

    var serverName: String {
        descriptor.serverName
    }

    var canSignIn: Bool {
        guard supportsInteractiveAuthorization else { return false }

        switch state {
        case .notAuthorized:
            return true
        case let .failed(error):
            return error.code == .mcp(.authorizationCallbackMissing)
                || error.code == .mcp(.authorizationCallbackMismatch)
        case .loading, .ready:
            return false
        }
    }

    var canSignOut: Bool {
        guard supportsInteractiveAuthorization,
              case .ready(_, .signedIn) = state else {
            return false
        }
        return true
    }

    private var supportsInteractiveAuthorization: Bool {
        guard case let .remote(remoteConfig) = descriptor.config else {
            return false
        }
        return remoteConfig.hasStaticAuthorizationHeader == false
    }
}
