#if os(macOS)
import MCP
import XCTest

@testable import Valdis

final class MCPServerSessionTests: XCTestCase {
    func testConnectStoresInitializationAndAllToolPages() async throws {
        let transports = await InMemoryTransport.createConnectedPair()
        let server = Server(
            name: "fixture-server",
            version: "1.0.0",
            capabilities: .init(tools: .init())
        )
        await server.withMethodHandler(ListTools.self) { parameters in
            if parameters.cursor == nil {
                return ListTools.Result(
                    tools: [Tool(name: "first", description: nil, inputSchema: [:])],
                    nextCursor: "second-page"
                )
            }
            return ListTools.Result(
                tools: [Tool(name: "second", description: nil, inputSchema: [:])]
            )
        }
        try await server.start(transport: transports.server)

        let client = Client(
            name: "fixture-client",
            version: "1.0.0",
            configuration: .strict
        )
        let session: MCPServerSession
        do {
            session = try await MCPServerSession.connect(
                serverName: "fixture",
                client: client,
                transport: transports.client
            )
        } catch {
            let appError = AppError.from(error)
            await server.stop()
            throw appError
        }

        let snapshot = await session.snapshot()
        XCTAssertEqual(snapshot?.initialization.serverInfo.name, "fixture-server")
        XCTAssertEqual(snapshot?.tools.map(\.name), ["first", "second"])

        await session.disconnect()
        let disconnectedSnapshot = await session.snapshot()
        XCTAssertNil(disconnectedSnapshot)
        do {
            try await client.ping()
            XCTFail("Expected the owned client to be disconnected")
        } catch {
            // Expected: disconnect removes the client's transport.
        }
        await server.stop()
    }

    func testInitializationFailureIsMappedAndTornDown() async {
        let client = Client(
            name: "fixture-client",
            version: "1.0.0",
            configuration: .strict
        )
        let unpairedTransport = InMemoryTransport()

        do {
            let session = try await MCPServerSession.connect(
                serverName: "broken",
                client: client,
                transport: unpairedTransport
            )
            await session.disconnect()
            XCTFail("Expected initialization to fail")
        } catch let error as AppError {
            XCTAssertEqual(error.code, .mcp(.initializationFailed))
            XCTAssertEqual(error.details?.entries["server"], "broken")
        } catch {
            XCTFail("Expected AppError, received \(error)")
        }
    }

    func testConnectCancellationTerminatesOwnedLocalProcess() async throws {
        let process = try await MCPStdioProcess.launch(
            config: MCPLocalServerConfig(
                command: "/bin/sh",
                args: ["-c", "while :; do :; done"]
            )
        )
        let client = Client(
            name: "fixture-client",
            version: "1.0.0",
            configuration: .strict
        )
        let task = Task<MCPServerSession, any Error> {
            try await MCPServerSession.connect(
                serverName: "cancelled",
                client: client,
                transport: process.transport,
                localProcess: process
            )
        }

        task.cancel()
        do {
            let session = try await task.value
            await session.disconnect()
            XCTFail("Expected connection cancellation")
        } catch let error as AppError {
            XCTAssertEqual(error.code, .inference(.cancelled))
        } catch {
            XCTFail("Expected AppError, received \(error)")
        }

        let isRunning = await process.isRunning
        XCTAssertFalse(isRunning)
    }

    func testToolsListFailureIsMappedAndTornDown() async throws {
        let transports = await InMemoryTransport.createConnectedPair()
        let server = Server(name: "no-tools", version: "1.0.0")
        try await server.start(transport: transports.server)
        let client = Client(
            name: "fixture-client",
            version: "1.0.0",
            configuration: .strict
        )

        do {
            let session = try await MCPServerSession.connect(
                serverName: "no-tools",
                client: client,
                transport: transports.client
            )
            await session.disconnect()
            XCTFail("Expected tools/list to fail")
        } catch let error as AppError {
            XCTAssertEqual(error.code, .mcp(.toolsListFailed))
        } catch {
            XCTFail("Expected AppError, received \(error)")
        }

        do {
            try await client.ping()
            XCTFail("Expected failure cleanup to disconnect the owned client")
        } catch {
            // Expected: failed inspection tears the session down.
        }
        await server.stop()
    }
}
#endif
