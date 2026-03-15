import XCTest
@testable import Valdis

final class ToolExecutionRuntimeSupportTests: XCTestCase {
    func testExecuteWithTimeoutThrowsCancellationBeforeStartingOperation() async {
        let request = ToolExecutionRequest(
            toolCallID: UUID(),
            toolName: NearbyPlacesTool.name,
            arguments: .object([:]),
            executionPolicy: ToolExecutionPolicyDTO(
                timeout_seconds: 15
            )
        )
        let gate = AsyncStream.makeStream(of: Void.self)
        let didExecute = ExecutionFlag()

        let task = Task {
            for await _ in gate.stream {
                break
            }
            return try await ToolExecutionRuntimeSupport.executeWithTimeout(
                request: request
            ) {
                await didExecute.set()
                return .success(
                    ToolExecutionResult(
                        toolCallID: request.toolCallID,
                        toolName: request.toolName,
                        output: .object([:])
                    )
                )
            }
        }

        task.cancel()
        gate.continuation.yield(())
        gate.continuation.finish()

        do {
            _ = try await task.value
            XCTFail("Expected cancellation to propagate")
        } catch is CancellationError {
        } catch {
            XCTFail("Expected CancellationError, got \(error)")
        }

        let executed = await didExecute.value()
        XCTAssertFalse(executed)
    }
}

private actor ExecutionFlag {
    private var executed = false

    func set() {
        executed = true
    }

    func value() -> Bool {
        executed
    }
}
