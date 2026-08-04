#if os(macOS)
import Foundation
import MCP
import XCTest

@testable import Valdis

final class MCPServersClientTests: XCTestCase {
    func testReloadInspectsEveryServerAndKeepsFailuresScoped() async throws {
        let resources = MCPServersClientTestResources()
        let config = MCPConfig(
            servers: [
                "ready": .local(MCPLocalServerConfig(command: "unused")),
                "broken": .local(MCPLocalServerConfig(command: "unused")),
            ]
        )
        let client = MCPServersClient.live(
            configFileClient: MCPConfigFileClient(
                reload: {
                    MCPConfigFileSnapshot(
                        fileURL: URL(fileURLWithPath: "/tmp/mcp.json"),
                        config: config
                    )
                },
                openInDefaultEditor: {}
            ),
            connect: { serverName, _ in
                guard serverName == "ready" else {
                    throw AppError(code: .mcp(.processLaunchFailed))
                }
                return try await makeReadyMCPServerSession(
                    serverName: serverName,
                    resources: resources
                )
            }
        )

        let updates = MCPServersSnapshotRecorder()
        try await client.reload { snapshot in
            await updates.record(snapshot)
        }
        guard let result = await updates.latest() else {
            await client.disconnectAll()
            await resources.stopServers()
            XCTFail("Expected at least one servers snapshot")
            return
        }
        let snapshots = result.servers

        XCTAssertEqual(result.fileURL.path, "/tmp/mcp.json")
        XCTAssertEqual(snapshots.map(\.serverName), ["broken", "ready"])
        XCTAssertTrue(snapshots.allSatisfy(\.isEnabled))

        guard case let .failed(error) = snapshots[0].status else {
            await client.disconnectAll()
            await resources.stopServers()
            XCTFail("Expected the broken server to fail")
            return
        }
        XCTAssertEqual(error.code, .mcp(.processLaunchFailed))
        XCTAssertEqual(error.details?.entries["server"], "broken")

        guard case let .ready(snapshot) = snapshots[1].status else {
            await client.disconnectAll()
            await resources.stopServers()
            XCTFail("Expected the ready server to expose its snapshot")
            return
        }
        XCTAssertEqual(snapshot.initialization.serverInfo.name, "fixture-server")
        XCTAssertEqual(snapshot.tools.map(\.name), ["fixture-tool"])

        await client.disconnectAll()
        let sdkClients = await resources.clients()
        for sdkClient in sdkClients {
            do {
                try await sdkClient.ping()
                XCTFail("Expected disconnectAll to disconnect every owned session")
            } catch {
                // Expected: the facade owns and disconnects active sessions.
            }
        }
        await resources.stopServers()
    }

    func testReloadPublishesReadyServerWhilePeerIsStalled() async throws {
        let resources = MCPServersClientTestResources()
        let updates = MCPServersSnapshotRecorder()
        let readyPublished = XCTestExpectation(
            description: "Ready server publishes while its peer is stalled"
        )
        let config = MCPConfig(
            servers: [
                "ready": .local(MCPLocalServerConfig(command: "unused")),
                "stalled": .local(MCPLocalServerConfig(command: "unused")),
            ]
        )
        let client = MCPServersClient.live(
            configFileClient: MCPConfigFileClient(
                reload: {
                    MCPConfigFileSnapshot(
                        fileURL: URL(fileURLWithPath: "/tmp/mcp.json"),
                        config: config
                    )
                },
                openInDefaultEditor: {}
            ),
            connect: { serverName, _ in
                if serverName == "stalled" {
                    try await Task.sleep(for: .seconds(3_600))
                    throw CancellationError()
                }
                return try await makeReadyMCPServerSession(
                    serverName: serverName,
                    resources: resources
                )
            }
        )
        let reloadTask = Task<Void, any Error> {
            try await client.reload { snapshot in
                let newlySettledServers = await updates.record(snapshot)
                if newlySettledServers.contains("ready") {
                    readyPublished.fulfill()
                }
            }
        }

        await fulfillment(of: [readyPublished], timeout: 1.0)
        guard let latest = await updates.latest() else {
            reloadTask.cancel()
            _ = try? await reloadTask.value
            await client.disconnectAll()
            await resources.stopServers()
            XCTFail("Expected an incremental servers snapshot")
            return
        }
        let readyStatus = latest.servers.first { $0.serverName == "ready" }?.status
        let stalledStatus = latest.servers.first { $0.serverName == "stalled" }?.status
        guard case .some(.ready) = readyStatus else {
            reloadTask.cancel()
            _ = try? await reloadTask.value
            await client.disconnectAll()
            await resources.stopServers()
            XCTFail("Expected the ready server to complete independently")
            return
        }
        guard case .some(.loading) = stalledStatus else {
            reloadTask.cancel()
            _ = try? await reloadTask.value
            await client.disconnectAll()
            await resources.stopServers()
            XCTFail("Expected the stalled server to remain loading")
            return
        }

        reloadTask.cancel()
        _ = try? await reloadTask.value
        await client.disconnectAll()
        await resources.stopServers()
    }
}

private func makeReadyMCPServerSession(
    serverName: String,
    resources: MCPServersClientTestResources
) async throws -> MCPServerSession {
    let transports = await InMemoryTransport.createConnectedPair()
    let server = Server(
        name: "fixture-server",
        version: "1.0.0",
        capabilities: .init(tools: .init())
    )
    await server.withMethodHandler(ListTools.self) { _ in
        ListTools.Result(
            tools: [
                Tool(
                    name: "fixture-tool",
                    description: nil,
                    inputSchema: [:]
                )
            ]
        )
    }
    try await server.start(transport: transports.server)

    let sdkClient = Client(
        name: "fixture-client",
        version: "1.0.0",
        configuration: .strict
    )
    do {
        let session = try await MCPServerSession.connect(
            serverName: serverName,
            client: sdkClient,
            transport: transports.client
        )
        await resources.append(server: server, client: sdkClient)
        return session
    } catch {
        await server.stop()
        throw error
    }
}

private actor MCPServersSnapshotRecorder {
    private var latestSnapshot: MCPServersSnapshot?
    private var settledServerNames: Set<String> = []

    @discardableResult
    func record(_ snapshot: MCPServersSnapshot) -> Set<String> {
        latestSnapshot = snapshot
        let currentSettledNames = Set(snapshot.servers.compactMap { server -> String? in
            switch server.status {
            case .loading:
                return nil
            case .ready, .failed:
                return server.serverName
            }
        })
        let newlySettledNames = currentSettledNames.subtracting(settledServerNames)
        settledServerNames.formUnion(currentSettledNames)
        return newlySettledNames
    }

    func latest() -> MCPServersSnapshot? {
        latestSnapshot
    }
}

private actor MCPServersClientTestResources {
    private var activeServers: [Server] = []
    private var connectedClients: [Client] = []

    func append(server: Server, client: Client) {
        activeServers.append(server)
        connectedClients.append(client)
    }

    func clients() -> [Client] {
        connectedClients
    }

    func stopServers() async {
        let servers = activeServers
        activeServers.removeAll()
        for server in servers {
            await server.stop()
        }
    }
}
#endif
