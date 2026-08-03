import XCTest
@testable import Valdis

final class MCPConfigParserTests: XCTestCase {
    private let fileURL = URL(fileURLWithPath: "/tmp/mcp.json", isDirectory: false)

    func testParsesLocalAndRemoteServersAndIgnoresUnusedFields() throws {
        let contents = """
        {
          "version": 1,
          "mcpServers": {
            "local-search": {
              "command": "npx",
              "args": ["-y", "@example/search-mcp"],
              "env": {"API_KEY": "local-key"},
              "headers": 42,
              "custom": true
            },
            "remote-search": {
              "url": "https://mcp.example.com/mcp",
              "headers": {
                "Authorization": "Bearer remote-token",
                "X-API-Key": "remote-key"
              },
              "args": 42,
              "env": false,
              "custom": true
            }
          }
        }
        """

        let config = try MCPConfigParser.parse(contents: contents, fileURL: fileURL)

        XCTAssertEqual(
            config.servers["local-search"],
            .local(
                MCPLocalServerConfig(
                    command: "npx",
                    args: ["-y", "@example/search-mcp"],
                    env: ["API_KEY": "local-key"]
                )
            )
        )
        XCTAssertEqual(
            config.servers["remote-search"],
            .remote(
                MCPRemoteServerConfig(
                    url: URL(string: "https://mcp.example.com/mcp")!,
                    headers: [
                        "Authorization": "Bearer remote-token",
                        "X-API-Key": "remote-key"
                    ]
                )
            )
        )
    }

    func testRejectsServerWithCommandAndURL() throws {
        let contents = """
        {"mcpServers":{"search":{"command":"npx","url":"https://mcp.example.com/mcp"}}}
        """

        XCTAssertThrowsError(try MCPConfigParser.parse(contents: contents, fileURL: fileURL)) { error in
            guard case let MCPConfigError.conflictingTransports(_, serverName) = error,
                serverName == "search"
            else {
                return XCTFail("Unexpected error: \(error)")
            }
        }
    }

    func testRejectsServerWithoutCommandOrURL() throws {
        let contents = """
        {"mcpServers":{"search":{"custom":true}}}
        """

        XCTAssertThrowsError(try MCPConfigParser.parse(contents: contents, fileURL: fileURL)) { error in
            guard case let MCPConfigError.missingTransport(_, serverName) = error,
                serverName == "search"
            else {
                return XCTFail("Unexpected error: \(error)")
            }
        }
    }

    func testRejectsInvalidLocalEnv() throws {
        let contents = """
        {"mcpServers":{"search":{"command":"npx","env":{"API_KEY":42}}}}
        """

        XCTAssertThrowsError(try MCPConfigParser.parse(contents: contents, fileURL: fileURL)) { error in
            guard case let MCPConfigError.invalidEnvValue(_, serverName) = error,
                serverName == "search"
            else {
                return XCTFail("Unexpected error: \(error)")
            }
        }
    }

    func testRejectsInvalidRemoteHeaders() throws {
        let contents = """
        {"mcpServers":{"search":{"url":"https://mcp.example.com/mcp","headers":{"X-API-Key":42}}}}
        """

        XCTAssertThrowsError(try MCPConfigParser.parse(contents: contents, fileURL: fileURL)) { error in
            guard case let MCPConfigError.invalidHeadersValue(_, serverName) = error,
                serverName == "search"
            else {
                return XCTFail("Unexpected error: \(error)")
            }
        }
    }
}
