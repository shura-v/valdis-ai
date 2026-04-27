//
//  MCP-example.swift
//  Valdis
//
//  Created by super on 26.04.2026.
//


import Foundation
import MCP
import System

struct MCPConfig: Decodable {
    let mcpServers: [String: MCPServerConfig]
}

struct MCPServerConfig: Decodable {
    let command: String
    let args: [String]?
    let env: [String: String]?
}

actor MCPServerSession {
    let name: String
    private let config: MCPServerConfig

    private var process: Process?
    private var client: Client?

    init(name: String, config: MCPServerConfig) {
        self.name = name
        self.config = config
    }

    func start(commandResolver: (String) throws -> String) async throws {
        let executable = try commandResolver(config.command)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = config.args ?? []

        var env = ProcessInfo.processInfo.environment
        config.env?.forEach { env[$0.key] = $0.value }
        process.environment = env

        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()

        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        try process.run()

        Task.detached { [name] in
            for try await line in stderrPipe.fileHandleForReading.bytes.lines {
                print("[mcp:\(name)] \(line)")
            }
        }

        let transport = StdioTransport(
            input: FileDescriptor(rawValue: stdoutPipe.fileHandleForReading.fileDescriptor),
            output: FileDescriptor(rawValue: stdinPipe.fileHandleForWriting.fileDescriptor)
        )

        let client = Client(name: "Valdis", version: "1.0.0")
        _ = try await client.connect(transport: transport)

        self.process = process
        self.client = client
    }

    func listTools() async throws -> [Tool] {
        guard let client else { throw MCPRuntimeError.notStarted(name) }
        let (tools, _) = try await client.listTools()
        return tools
    }

    func callTool(name: String, arguments: [String: Value]) async throws -> CallTool.Result {
        guard let client else { throw MCPRuntimeError.notStarted(self.name) }
        return try await client.callTool(name: name, arguments: arguments)
    }

    func stop() {
        process?.terminate()
        process = nil
        client = nil
    }
}

actor MCPManager {
    private var sessions: [String: MCPServerSession] = [:]

    func load(
        from data: Data,
        commandResolver: @escaping (String) throws -> String
    ) async throws {
        let config = try JSONDecoder().decode(MCPConfig.self, from: data)

        for (name, serverConfig) in config.mcpServers {
            let session = MCPServerSession(name: name, config: serverConfig)
            try await session.start(commandResolver: commandResolver)
            sessions[name] = session
        }
    }

    func allTools() async throws -> [RegisteredMCPTool] {
        var result: [RegisteredMCPTool] = []

        for (serverName, session) in sessions {
            let tools = try await session.listTools()

            result += tools.map {
                RegisteredMCPTool(
                    serverName: serverName,
                    tool: $0,
                    exposedName: "mcp__\(sanitize(serverName))__\(sanitize($0.name))"
                )
            }
        }

        return result
    }

    func callExposedTool(
        exposedName: String,
        arguments: [String: Value]
    ) async throws -> CallTool.Result {
        let parsed = try parseExposedToolName(exposedName)

        guard let session = sessions[parsed.serverName] else {
            throw MCPRuntimeError.serverNotFound(parsed.serverName)
        }

        return try await session.callTool(
            name: parsed.toolName,
            arguments: arguments
        )
    }

    func stopAll() {
        for session in sessions.values {
            Task { await session.stop() }
        }
        sessions.removeAll()
    }
}

struct RegisteredMCPTool {
    let serverName: String
    let tool: Tool
    let exposedName: String
}

enum MCPRuntimeError: Error {
    case notStarted(String)
    case serverNotFound(String)
    case badToolName(String)
}

private func sanitize(_ value: String) -> String {
    value
        .replacingOccurrences(of: "-", with: "_")
        .replacingOccurrences(of: ".", with: "_")
        .replacingOccurrences(of: "/", with: "_")
}

private func parseExposedToolName(_ value: String) throws -> (serverName: String, toolName: String) {
    let prefix = "mcp__"
    guard value.hasPrefix(prefix) else {
        throw MCPRuntimeError.badToolName(value)
    }

    let parts = value.dropFirst(prefix.count).split(separator: "__", maxSplits: 1)
    guard parts.count == 2 else {
        throw MCPRuntimeError.badToolName(value)
    }

    return (
        serverName: String(parts[0]).replacingOccurrences(of: "_", with: "-"),
        toolName: String(parts[1]).replacingOccurrences(of: "_", with: "-")
    )
}
