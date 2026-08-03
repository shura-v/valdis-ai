#if os(macOS)
import MCP
import XCTest
@testable import Valdis

final class MCPStdioProcessTests: XCTestCase {
    func testLaunchBridgesProcessStdioToSDKTransport() async throws {
        let process = try await MCPStdioProcess.launch(
            config: MCPLocalServerConfig(command: "/bin/cat")
        )
        let transport = process.transport
        let payload = Data(#"{"jsonrpc":"2.0","method":"ping"}"#.utf8)

        let received: Data?
        do {
            try await transport.connect()
            try await transport.send(payload)
            let stream = await transport.receive()
            received = try await firstValue(in: stream)
            await transport.disconnect()
            await process.terminate()
        } catch {
            await transport.disconnect()
            await process.terminate()
            throw error
        }

        XCTAssertEqual(received, payload)
    }

    func testTerminateEscalatesWhenProcessIgnoresSIGTERM() async throws {
        let process = try await MCPStdioProcess.launch(
            config: MCPLocalServerConfig(
                command: "/bin/sh",
                args: ["-c", "trap '' TERM; printf 'ready\\n'; while :; do :; done"]
            )
        )
        let transport = process.transport

        let readyMessage: Data?
        do {
            try await transport.connect()
            let stream = await transport.receive()
            readyMessage = try await firstValue(in: stream)
            await transport.disconnect()
            await process.terminate()
        } catch {
            await transport.disconnect()
            await process.terminate()
            throw error
        }

        let isRunning = await process.isRunning
        XCTAssertEqual(readyMessage, Data("ready".utf8))
        XCTAssertFalse(isRunning)
    }

    private func firstValue(
        in stream: AsyncThrowingStream<Data, Error>
    ) async throws -> Data? {
        try await withThrowingTaskGroup(of: Data?.self) { group in
            group.addTask {
                var iterator = stream.makeAsyncIterator()
                return try await iterator.next()
            }
            group.addTask {
                try await Task.sleep(for: .seconds(1))
                return nil
            }

            guard let value = try await group.next() else {
                return nil
            }
            group.cancelAll()
            return value
        }
    }
}
#endif
