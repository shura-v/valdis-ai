import Foundation
import MCP
import XCTest

@testable import Valdis

final class MCPToolSourceOperationTests: XCTestCase {
    func testPaginationCleansUpTransport() async throws {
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

        let connection = MCPToolSourceConnection(
            client: makeClient(),
            transport: transports.client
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
        await assertDisconnected(transports.client)
        await server.stop()
    }

    func testToolsListFailureCleansUpTransport() async throws {
        let transports = await InMemoryTransport.createConnectedPair()
        let server = Server(name: "no-tools", version: "1.0.0")
        try await server.start(transport: transports.server)
        let connection = MCPToolSourceConnection(
            client: makeClient(),
            transport: transports.client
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

        await assertDisconnected(transports.client)
        await server.stop()
    }

    func testInitializationFailureReportsServer() async {
        let connection = MCPToolSourceConnection(
            client: makeClient(),
            transport: InMemoryTransport()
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
    }

    func testCancellationCleansUpRemoteTransport() async throws {
        let transports = await InMemoryTransport.createConnectedPair()
        let handlerStarted = AsyncSignal()
        let releaseHandler = AsyncSignal()
        let operationFinished = AsyncSignal()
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
            transport: transports.client
        )
        let task = Task<[Tool], any Error> {
            do {
                let tools = try await connection.loadTools(serverName: "cancelled-remote")
                await operationFinished.send()
                return tools
            } catch {
                await operationFinished.send()
                throw error
            }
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
        let didFinishOperation = await waitForSignal(
            operationFinished,
            description: "cancelled operation to finish"
        )
        guard didFinishOperation else {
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
        await server.stop()
    }

    func testToolCallSendsNameAndArgumentsAndCleansUpTransport() async throws {
        let transports = await InMemoryTransport.createConnectedPair()
        let receivedCall = LockedValue<CallTool.Parameters?>(nil)
        let server = Server(
            name: "fixture-server",
            version: "1.0.0",
            capabilities: .init(tools: .init())
        )
        await server.withMethodHandler(CallTool.self) { parameters in
            receivedCall.set(parameters)
            return CallTool.Result(
                content: [.text(text: "found", annotations: nil, _meta: nil)],
                isError: false
            )
        }
        try await server.start(transport: transports.server)
        let connection = MCPToolSourceConnection(
            client: makeClient(),
            transport: transports.client
        )

        let result: CallTool.Result
        do {
            result = try await connection.callTool(
                serverName: "fixture",
                toolName: "search",
                arguments: ["query": .string("x")]
            )
        } catch {
            await server.stop()
            throw error
        }

        XCTAssertEqual(result.content, [.text(text: "found", annotations: nil, _meta: nil)])
        XCTAssertEqual(result.isError, false)
        XCTAssertEqual(receivedCall.get()?.name, "search")
        XCTAssertEqual(receivedCall.get()?.arguments, ["query": .string("x")])
        await assertDisconnected(transports.client)
        await server.stop()
    }

    func testToolCallFailureReportsServerAndCleansUpTransport() async throws {
        let transports = await InMemoryTransport.createConnectedPair()
        let server = Server(name: "no-tools", version: "1.0.0")
        try await server.start(transport: transports.server)
        let connection = MCPToolSourceConnection(
            client: makeClient(),
            transport: transports.client
        )

        do {
            _ = try await connection.callTool(serverName: "no-tools", toolName: "search", arguments: [:])
            XCTFail("Expected tools/call to fail")
        } catch let error as AppError {
            XCTAssertEqual(error.code, .mcp(.toolCallFailed))
            XCTAssertEqual(error.details?.entries["server"], "no-tools")
        } catch {
            XCTFail("Expected AppError, received \(error)")
        }

        await assertDisconnected(transports.client)
        await server.stop()
    }

    func testToolCallCancellationCleansUpTransport() async throws {
        let transports = await InMemoryTransport.createConnectedPair()
        let handlerStarted = AsyncSignal()
        let releaseHandler = AsyncSignal()
        let operationFinished = AsyncSignal()
        let server = Server(
            name: "slow-tool",
            version: "1.0.0",
            capabilities: .init(tools: .init())
        )
        await server.withMethodHandler(CallTool.self) { _ in
            await handlerStarted.send()
            await releaseHandler.wait()
            return CallTool.Result()
        }
        try await server.start(transport: transports.server)
        let connection = MCPToolSourceConnection(
            client: makeClient(),
            transport: transports.client
        )
        let task = Task<CallTool.Result, any Error> {
            defer { Task { await operationFinished.send() } }
            return try await connection.callTool(serverName: "slow", toolName: "search", arguments: [:])
        }

        guard await waitForSignal(handlerStarted, description: "tools/call to start") else {
            task.cancel()
            await releaseHandler.send()
            await server.stop()
            return
        }
        task.cancel()
        guard await waitForSignal(operationFinished, description: "cancelled call to finish") else {
            await releaseHandler.send()
            await server.stop()
            return
        }
        await assertDisconnected(transports.client)
        await releaseHandler.send()

        do {
            _ = try await task.value
            XCTFail("Expected call cancellation")
        } catch let error as AppError {
            XCTAssertEqual(error.code, .inference(.cancelled))
        } catch {
            XCTFail("Expected AppError, received \(error)")
        }
        await server.stop()
    }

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
