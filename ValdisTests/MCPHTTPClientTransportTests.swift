import Foundation
import MCP
import XCTest

@testable import Valdis

final class MCPHTTPClientTransportTests: XCTestCase {
    override func tearDown() {
        MCPURLProtocolStub.handler = nil
        super.tearDown()
    }

    func testLiteralHeadersApplyWithoutOverridingSDKOwnedHeaders() async throws {
        let capturedRequest = LockedValue<URLRequest?>(nil)
        MCPURLProtocolStub.handler = { request in
            if request.httpMethod == "POST" {
                capturedRequest.set(request)
            }
            return HTTPURLResponse(
                url: request.url!,
                statusCode: 202,
                httpVersion: nil,
                headerFields: nil
            )!
        }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MCPURLProtocolStub.self]
        let config = MCPRemoteServerConfig(
            url: URL(string: "https://mcp.example.com")!,
            headers: [
                "aCcEpT": "text/plain",
                "Authorization": "Bearer literal-token",
                "Cache-Control": "max-age=3600",
                "cOnTeNt-TyPe": "text/plain",
                "MCP-Protocol-Version": "user-version",
                "mcp-session-id": "user-session",
                "X-API-Key": "literal-api-key"
            ]
        )
        let transport = config.makeHTTPClientTransport(configuration: configuration)

        do {
            try await transport.connect()
            try await transport.send(Data(#"{"jsonrpc":"2.0","method":"ping"}"#.utf8))
            await transport.disconnect()
        } catch {
            await transport.disconnect()
            throw error
        }

        let request = try XCTUnwrap(capturedRequest.get())
        XCTAssertEqual(
            request.value(forHTTPHeaderField: "Accept"),
            "application/json, text/event-stream"
        )
        XCTAssertEqual(
            request.value(forHTTPHeaderField: "Authorization"),
            "Bearer literal-token"
        )
        XCTAssertNil(request.value(forHTTPHeaderField: "Cache-Control"))
        XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
        let protocolVersion = request.value(forHTTPHeaderField: "MCP-Protocol-Version")
        XCTAssertNotNil(protocolVersion)
        XCTAssertNotEqual(
            protocolVersion,
            "user-version"
        )
        XCTAssertNil(request.value(forHTTPHeaderField: "MCP-Session-Id"))
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-API-Key"), "literal-api-key")
    }
}

private final class MCPURLProtocolStub: URLProtocol {
    nonisolated(unsafe) static var handler: (@Sendable (URLRequest) -> HTTPURLResponse)?

    override class func canInit(with request: URLRequest) -> Bool {
        true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let handler = Self.handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }

        let response = handler(request)
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
