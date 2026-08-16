import Foundation
import MCP

extension MCPRemoteServerConfig {
    var hasStaticAuthorizationHeader: Bool {
        headers.keys.contains {
            $0.caseInsensitiveCompare("Authorization") == .orderedSame
        }
    }

    func makeHTTPClientTransport(
        configuration: URLSessionConfiguration = .default,
        authorizer: (any HTTPClientAuthorizer)? = nil
    ) -> HTTPClientTransport {
        let sdkOwnedHeaderNames = Self.sdkOwnedHeaderNames
        let literalHeaders = headers
            .filter { sdkOwnedHeaderNames.contains($0.key.lowercased()) == false }
            .sorted { lhs, rhs in
                let lhsName = lhs.key.lowercased()
                let rhsName = rhs.key.lowercased()
                return lhsName == rhsName ? lhs.key < rhs.key : lhsName < rhsName
            }

        return HTTPClientTransport(
            endpoint: url,
            configuration: configuration,
            authorizer: authorizer,
            requestModifier: { request in
                var modifiedRequest = request
                for (name, value) in literalHeaders {
                    modifiedRequest.setValue(value, forHTTPHeaderField: name)
                }
                return modifiedRequest
            }
        )
    }

    private static var sdkOwnedHeaderNames: Set<String> {
        [
            "accept",
            "cache-control",
            "connection",
            "content-length",
            "content-type",
            "host",
            "last-event-id",
            "mcp-protocol-version",
            "mcp-session-id",
            "transfer-encoding"
        ]
    }
}
