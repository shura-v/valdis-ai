import Foundation
import MCP
import XCTest

@testable import Valdis

final class MCPToolSourceOperationTests: XCTestCase {
    func testPaginationCleansUpTransportAndOwnedProcess() async throws {
        let transports = await InMemoryTransport.createConnectedPair()
        let receivedCursors = LockedValue<[String?]>([])
        let server = Server(
            name: "fixture-server",
            version: "1.0.0",
            capabilities: .init(tools: .init())
        )
        await server.withMethodHandler(ListTools.self) { parameters in
            receivedCursors.withValue { $0.append(parameters.cursor) }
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

        let cleanupCount = LockedValue(0)
        let connection = MCPToolSourceConnection(
            client: makeClient(),
            transport: transports.client,
            terminateProcess: {
                cleanupCount.withValue { $0 += 1 }
            }
        )
        let tools: [Tool]
        do {
            tools = try await connection.loadTools(serverName: "fixture")
        } catch {
            await server.stop()
            throw error
        }

        XCTAssertEqual(tools.map(\.name), ["first", "second"])
        XCTAssertEqual(receivedCursors.get(), [nil, "second-page"])
        XCTAssertEqual(cleanupCount.get(), 1)
        await assertDisconnected(transports.client)
        await server.stop()
    }

    func testToolsListFailureCleansUpTransportAndOwnedProcess() async throws {
        let transports = await InMemoryTransport.createConnectedPair()
        let server = Server(name: "no-tools", version: "1.0.0")
        try await server.start(transport: transports.server)
        let cleanupCount = LockedValue(0)
        let connection = MCPToolSourceConnection(
            client: makeClient(),
            transport: transports.client,
            terminateProcess: {
                cleanupCount.withValue { $0 += 1 }
            }
        )

        do {
            _ = try await connection.loadTools(serverName: "no-tools")
            XCTFail("Expected tools/list to fail")
        } catch let error as AppError {
            XCTAssertEqual(error.code, .mcp(.toolsListFailed))
            XCTAssertEqual(error.details?.entries["server"], "no-tools")
        } catch {
            XCTFail("Expected AppError, received \(error)")
        }

        XCTAssertEqual(cleanupCount.get(), 1)
        await assertDisconnected(transports.client)
        await server.stop()
    }

    func testInitializationFailureCleansUpOwnedProcess() async {
        let cleanupCount = LockedValue(0)
        let connection = MCPToolSourceConnection(
            client: makeClient(),
            transport: InMemoryTransport(),
            terminateProcess: {
                cleanupCount.withValue { $0 += 1 }
            }
        )

        do {
            _ = try await connection.loadTools(serverName: "broken")
            XCTFail("Expected initialization to fail")
        } catch let error as AppError {
            XCTAssertEqual(error.code, .mcp(.initializationFailed))
            XCTAssertEqual(error.details?.entries["server"], "broken")
        } catch {
            XCTFail("Expected AppError, received \(error)")
        }

        XCTAssertEqual(cleanupCount.get(), 1)
    }

    #if os(macOS)
    func testCancellationTerminatesOwnedLocalProcess() async throws {
        let process = try await MCPStdioProcess.launch(
            config: MCPLocalServerConfig(
                command: "/bin/sh",
                args: ["-c", "while :; do :; done"]
            )
        )
        let connection = MCPToolSourceConnection(
            client: makeClient(),
            transport: process.transport,
            terminateProcess: {
                await process.terminate()
            }
        )
        let task = Task<[Tool], any Error> {
            try await connection.loadTools(serverName: "cancelled-local")
        }

        task.cancel()
        do {
            _ = try await task.value
            XCTFail("Expected connection cancellation")
        } catch let error as AppError {
            XCTAssertEqual(error.code, .inference(.cancelled))
        } catch {
            XCTFail("Expected AppError, received \(error)")
        }

        let isRunning = await process.isRunning
        XCTAssertFalse(isRunning)
    }
    #endif

    func testCancellationCleansUpRemoteTransport() async throws {
        let transports = await InMemoryTransport.createConnectedPair()
        let handlerStarted = AsyncSignal()
        let releaseHandler = AsyncSignal()
        let cleanupFinished = AsyncSignal()
        let cleanupCount = LockedValue(0)
        let server = Server(
            name: "slow-tools",
            version: "1.0.0",
            capabilities: .init(tools: .init())
        )
        await server.withMethodHandler(ListTools.self) { _ in
            await handlerStarted.send()
            await releaseHandler.wait()
            return ListTools.Result(tools: [])
        }
        try await server.start(transport: transports.server)
        let connection = MCPToolSourceConnection(
            client: makeClient(),
            transport: transports.client,
            terminateProcess: {
                cleanupCount.withValue { $0 += 1 }
                await cleanupFinished.send()
            }
        )
        let task = Task<[Tool], any Error> {
            try await connection.loadTools(serverName: "cancelled-remote")
        }

        let didStartHandler = await waitForSignal(
            handlerStarted,
            description: "tools/list to start"
        )
        guard didStartHandler else {
            task.cancel()
            await releaseHandler.send()
            await server.stop()
            return
        }
        task.cancel()
        let didFinishCleanup = await waitForSignal(
            cleanupFinished,
            description: "operation cleanup to finish"
        )
        guard didFinishCleanup else {
            await releaseHandler.send()
            await server.stop()
            return
        }
        await assertDisconnected(transports.client)
        await releaseHandler.send()

        do {
            _ = try await task.value
            XCTFail("Expected operation cancellation")
        } catch let error as AppError {
            XCTAssertEqual(error.code, .inference(.cancelled))
        } catch {
            XCTFail("Expected AppError, received \(error)")
        }
        XCTAssertEqual(cleanupCount.get(), 1)
        await server.stop()
    }

    #if os(iOS)
    func testRemoteInspectionIsSupportedOnIOS() throws {
        let descriptor = MCPToolSourceDescriptor(
            serverName: "remote",
            config: .remote(
                MCPRemoteServerConfig(url: URL(string: "https://mcp.example.com")!)
            )
        )

        XCTAssertNoThrow(try MCPToolSourceOperation.validatePlatformSupport(descriptor))
    }

    func testLocalInspectionIsUnsupportedWithoutLaunchingProcessOnIOS() async {
        let descriptor = MCPToolSourceDescriptor(
            serverName: "local",
            config: .local(
                MCPLocalServerConfig(command: "/definitely/missing/mcp-server")
            )
        )

        do {
            _ = try await MCPToolSourceOperation.inspect(descriptor)
            XCTFail("Expected local stdio to be rejected on iOS")
        } catch let error as AppError {
            XCTAssertEqual(error.code, .mcp(.stdioUnsupportedPlatform))
            XCTAssertEqual(error.details?.entries["server"], "local")
        } catch {
            XCTFail("Expected AppError, received \(error)")
        }
    }
    #endif

    private func makeClient() -> Client {
        Client(
            name: "fixture-client",
            version: "1.0.0",
            configuration: .strict
        )
    }

    private func assertDisconnected(
        _ transport: InMemoryTransport,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async {
        do {
            try await transport.send(Data())
            XCTFail("Expected operation cleanup to disconnect transport", file: file, line: line)
        } catch {
            // Expected: disconnected transports reject sends.
        }
    }
}

private actor AsyncSignal {
    private var isSignaled = false
    private var continuations: [UUID: CheckedContinuation<Void, Never>] = [:]

    func wait() async {
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !isSignaled, !Task.isCancelled else {
                    continuation.resume()
                    return
                }
                continuations[id] = continuation
            }
        } onCancel: {
            Task<Void, Never> {
                await self.cancelWait(id: id)
            }
        }
    }

    func send() {
        guard !isSignaled else { return }
        isSignaled = true
        let waitingContinuations = Array(continuations.values)
        continuations.removeAll()
        for continuation in waitingContinuations {
            continuation.resume()
        }
    }

    private func cancelWait(id: UUID) {
        continuations.removeValue(forKey: id)?.resume()
    }
}

private enum AsyncSignalWaitResult: Equatable, Sendable {
    case signaled
    case timedOut
}

private func waitForSignal(
    _ signal: AsyncSignal,
    description: String,
    timeout: Duration = .seconds(1),
    file: StaticString = #filePath,
    line: UInt = #line
) async -> Bool {
    let result = await withTaskGroup(of: AsyncSignalWaitResult.self) { group in
        group.addTask {
            await signal.wait()
            return .signaled
        }
        group.addTask {
            try? await Task.sleep(for: timeout)
            return .timedOut
        }

        let result = await group.next() ?? .timedOut
        group.cancelAll()
        return result
    }

    guard result == .signaled else {
        XCTFail("Timed out waiting for \(description)", file: file, line: line)
        return false
    }
    return true
}
