#if os(macOS)
import Dependencies
import Foundation
import MCP

struct MCPServersSnapshot: Equatable, Sendable {
    let fileURL: URL
    let servers: [MCPServerSnapshot]
}

struct MCPServerSnapshot: Equatable, Sendable {
    enum Status: Equatable, Sendable {
        case loading
        case ready(MCPServerSession.Snapshot)
        case failed(AppError)
    }

    let serverName: String
    let isEnabled: Bool
    let status: Status
}

struct MCPServersClient: Sendable {
    typealias SessionConnector = @Sendable (
        _ serverName: String,
        _ config: MCPServerConfig
    ) async throws -> MCPServerSession
    typealias SnapshotUpdate = @Sendable (MCPServersSnapshot) async -> Void

    var reload: @Sendable (_ update: SnapshotUpdate) async throws -> Void
    var disconnectAll: @Sendable () async -> Void
}

extension MCPServersClient {
    static func live(
        configFileClient: MCPConfigFileClient = .live,
        connect: @escaping SessionConnector = { serverName, config in
            try await MCPServerSession.connect(
                serverName: serverName,
                config: config
            )
        }
    ) -> Self {
        let runtime = MCPServersRuntime(
            configFileClient: configFileClient,
            connect: connect
        )
        return Self(
            reload: { update in
                try await runtime.reload(update: update)
            },
            disconnectAll: {
                await runtime.disconnectAll()
            }
        )
    }

    static let noop = Self(
        reload: { update in
            await update(
                MCPServersSnapshot(
                    fileURL: URL(fileURLWithPath: "/tmp/mcp.json"),
                    servers: []
                )
            )
        },
        disconnectAll: {}
    )

    static let preview = Self(
        reload: { update in
            await update(
                MCPServersSnapshot(
                    fileURL: URL(fileURLWithPath: "/tmp/mcp.json"),
                    servers: [
                        MCPServerSnapshot(
                            serverName: "Filesystem",
                            isEnabled: true,
                            status: .ready(
                                MCPServerSession.Snapshot(
                                    initialization: Initialize.Result(
                                        protocolVersion: Version.latest,
                                        capabilities: .init(tools: .init()),
                                        serverInfo: .init(
                                            name: "filesystem",
                                            version: "1.0.0"
                                        )
                                    ),
                                    tools: []
                                )
                            )
                        ),
                        MCPServerSnapshot(
                            serverName: "GitHub",
                            isEnabled: true,
                            status: .failed(AppError(code: .mcp(.invalidURLValue)))
                        ),
                        MCPServerSnapshot(
                            serverName: "Web Search",
                            isEnabled: true,
                            status: .loading
                        ),
                    ]
                )
            )
        },
        disconnectAll: {}
    )
}

private enum MCPServersClientKey: DependencyKey {
    static let liveValue = MCPServersClient.live()
    static let testValue = MCPServersClient.noop
    static let previewValue = MCPServersClient.preview
}

extension DependencyValues {
    var mcpServersClient: MCPServersClient {
        get { self[MCPServersClientKey.self] }
        set { self[MCPServersClientKey.self] = newValue }
    }
}

private actor MCPServersRuntime {
    private let configFileClient: MCPConfigFileClient
    private let connect: MCPServersClient.SessionConnector
    private var sessions: [String: MCPServerSession] = [:]
    private var reloadGeneration: UInt = 0

    init(
        configFileClient: MCPConfigFileClient,
        connect: @escaping MCPServersClient.SessionConnector
    ) {
        self.configFileClient = configFileClient
        self.connect = connect
    }

    func reload(update: MCPServersClient.SnapshotUpdate) async throws {
        reloadGeneration &+= 1
        let generation = reloadGeneration
        let previousSessions = Array(sessions.values)
        sessions.removeAll()
        await Self.disconnect(previousSessions)
        try checkCurrent(generation)

        let fileSnapshot: MCPConfigFileSnapshot
        do {
            fileSnapshot = try await configFileClient.reload()
            try checkCurrent(generation)
        } catch {
            try checkCurrent(generation)
            throw AppError.from(error)
        }

        let entries = fileSnapshot.config.servers.sorted { $0.key < $1.key }
        let connector = connect
        var connectedSessions: [String: MCPServerSession] = [:]
        var snapshots = Dictionary(
            uniqueKeysWithValues: entries.map { serverName, _ in
                (
                    serverName,
                    MCPServerSnapshot(
                        serverName: serverName,
                        isEnabled: true,
                        status: .loading
                    )
                )
            }
        )

        do {
            await update(
                makeSnapshot(
                    fileURL: fileSnapshot.fileURL,
                    servers: snapshots
                )
            )
            try checkCurrent(generation)

            try await withThrowingTaskGroup(of: MCPServerInspection.self) { group in
                for (serverName, config) in entries {
                    group.addTask {
                        try await Self.inspect(
                            serverName: serverName,
                            config: config,
                            connect: connector
                        )
                    }
                }

                do {
                    while let inspection = try await group.next() {
                        do {
                            try checkCurrent(generation)
                        } catch {
                            await inspection.session?.disconnect()
                            throw error
                        }

                        snapshots[inspection.serverName] = inspection.snapshot
                        if let session = inspection.session {
                            connectedSessions[inspection.serverName] = session
                            sessions[inspection.serverName] = session
                        }

                        await update(
                            makeSnapshot(
                                fileURL: fileSnapshot.fileURL,
                                servers: snapshots
                            )
                        )
                        try checkCurrent(generation)
                    }
                } catch {
                    group.cancelAll()
                    while group.isEmpty == false {
                        do {
                            if let pendingInspection = try await group.next() {
                                await pendingInspection.session?.disconnect()
                            }
                        } catch {
                            continue
                        }
                    }
                    throw error
                }
            }
        } catch {
            removeOwnedSessions(connectedSessions)
            await Self.disconnect(Array(connectedSessions.values))
            throw AppError.from(error)
        }
    }

    func disconnectAll() async {
        reloadGeneration &+= 1
        let activeSessions = Array(sessions.values)
        sessions.removeAll()
        await Self.disconnect(activeSessions)
    }

    private func checkCurrent(_ generation: UInt) throws {
        guard Task.isCancelled == false, reloadGeneration == generation else {
            throw AppError(code: .inference(.cancelled))
        }
    }

    private func makeSnapshot(
        fileURL: URL,
        servers: [String: MCPServerSnapshot]
    ) -> MCPServersSnapshot {
        MCPServersSnapshot(
            fileURL: fileURL,
            servers: servers.values.sorted { $0.serverName < $1.serverName }
        )
    }

    private func removeOwnedSessions(_ ownedSessions: [String: MCPServerSession]) {
        for (serverName, session) in ownedSessions
        where sessions[serverName] === session {
            sessions[serverName] = nil
        }
    }

    private static func inspect(
        serverName: String,
        config: MCPServerConfig,
        connect: MCPServersClient.SessionConnector
    ) async throws -> MCPServerInspection {
        let session: MCPServerSession
        do {
            session = try await connect(serverName, config)
        } catch {
            try Task.checkCancellation()
            return MCPServerInspection(
                serverName: serverName,
                snapshot: failedSnapshot(serverName: serverName, error: error),
                session: nil
            )
        }

        do {
            try Task.checkCancellation()
            guard let sessionSnapshot = await session.snapshot() else {
                await session.disconnect()
                return MCPServerInspection(
                    serverName: serverName,
                    snapshot: failedSnapshot(
                        serverName: serverName,
                        error: AppError(code: .mcp(.initializationFailed))
                    ),
                    session: nil
                )
            }
            try Task.checkCancellation()
            return MCPServerInspection(
                serverName: serverName,
                snapshot: MCPServerSnapshot(
                    serverName: serverName,
                    isEnabled: true,
                    status: .ready(sessionSnapshot)
                ),
                session: session
            )
        } catch {
            await session.disconnect()
            throw error
        }
    }

    private static func failedSnapshot(
        serverName: String,
        error: any Error
    ) -> MCPServerSnapshot {
        var appError = AppError.from(error)
        var details = appError.details?.entries ?? [:]
        details["server"] = serverName
        appError.details = AppErrorDetails(details)
        return MCPServerSnapshot(
            serverName: serverName,
            isEnabled: true,
            status: .failed(appError)
        )
    }

    private static func disconnect(_ sessions: [MCPServerSession]) async {
        for session in sessions {
            await session.disconnect()
        }
    }
}

private struct MCPServerInspection: Sendable {
    let serverName: String
    let snapshot: MCPServerSnapshot
    let session: MCPServerSession?
}
#endif
