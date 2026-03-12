import Dependencies
import XCTest
@testable import Valdis

final class ToolExecutorClientTests: XCTestCase {
    func testNoopReturnsToolExecutionUnavailableAppError() async {
        let request = ToolExecutionRequest(
            toolCallID: UUID(uuidString: "00000000-0000-0000-0000-000000000042")!,
            toolName: "location",
            arguments: .object([:])
        )

        let result = await ToolExecutorClient.noop.execute(request)

        guard case let .failure(error) = result else {
            return XCTFail("Expected noop executor to fail")
        }

        XCTAssertEqual(error.code, .inference(.toolExecutionUnavailable))
        XCTAssertEqual(error.details?.entries["tool_call_id"], request.toolCallID.uuidString)
        XCTAssertEqual(error.details?.entries["tool_name"], "location")
    }

    func testDependencyValueExecutesInjectedToolExecutor() async {
        let request = ToolExecutionRequest(
            toolCallID: UUID(uuidString: "00000000-0000-0000-0000-000000000099")!,
            toolName: "location",
            arguments: .object(["city": .string("Moscow")])
        )
        let expected = ToolExecutionResult(
            toolCallID: request.toolCallID,
            toolName: request.toolName,
            output: .object(["city": .string("Moscow"), "country": .string("RU")])
        )

        let result = await withDependencies {
            $0.toolExecutor = ToolExecutorClient(
                execute: { incoming in
                    XCTAssertEqual(incoming, request)
                    return .success(expected)
                }
            )
        } operation: {
            let probe = ToolExecutorProbe()
            return await probe.run(request)
        }

        XCTAssertEqual(result, .success(expected))
    }
}

private struct ToolExecutorProbe {
    @Dependency(\.toolExecutor) private var toolExecutor

    func run(_ request: ToolExecutionRequest) async -> ToolExecutionOutcome {
        await toolExecutor.execute(request)
    }
}
