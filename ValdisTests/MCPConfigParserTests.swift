import XCTest
@testable import Valdis

final class MCPConfigParserTests: XCTestCase {
    private let fileURL = URL(fileURLWithPath: "/tmp/mcp.json", isDirectory: false)

    func testParsesRemoteServersAndIgnoresUnusedFields() throws {
        let contents = """
        {
          "version": 1,
          "mcpServers": {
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
            config.servers["remote-search"],
            MCPRemoteServerConfig(
                url: URL(string: "https://mcp.example.com/mcp")!,
                headers: [
                    "Authorization": "Bearer remote-token",
                    "X-API-Key": "remote-key"
                ]
            )
        )
    }

    func testRejectsServerWithCommand() throws {
        for server in [
            #"{"command":"npx"}"#,
            #"{"command":"npx","url":"https://mcp.example.com/mcp"}"#
        ] {
            let contents = #"{"mcpServers":{"search":\#(server)}}"#

            XCTAssertThrowsError(try MCPConfigParser.parse(contents: contents, fileURL: fileURL)) { error in
                guard case let MCPConfigError.commandNotSupported(_, serverName) = error,
                    serverName == "search"
                else {
                    return XCTFail("Unexpected error: \(error)")
                }
                XCTAssertEqual((error as? MCPConfigError)?.appError.code, .mcp(.commandNotSupported))
            }
        }
    }

    func testRejectsServerWithoutURL() throws {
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
