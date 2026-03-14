import Dependencies
import XCTest
@testable import Valdis

final class ToolExecutorClientTests: XCTestCase {
    private let fixedTimeZone = TimeZone(secondsFromGMT: 0)!

    func testNoopReturnsToolExecutionUnavailableAppError() async {
        let request = ToolExecutionRequest(
            toolCallID: UUID(uuidString: "00000000-0000-0000-0000-000000000042")!,
            toolName: "nearby_places",
            arguments: .object([:])
        )

        let result = await ToolExecutorClient.noop.execute(request)

        guard case let .failure(error) = result else {
            return XCTFail("Expected noop executor to fail")
        }

        XCTAssertEqual(error.code, .inference(.toolExecutionUnavailable))
        XCTAssertEqual(error.details?.entries["tool_call_id"], request.toolCallID.uuidString)
        XCTAssertEqual(error.details?.entries["tool_name"], "nearby_places")
    }

    func testStubLiveReturnsTypedUnavailableError() async {
        let request = ToolExecutionRequest(
            toolCallID: UUID(uuidString: "00000000-0000-0000-0000-000000000043")!,
            toolName: "nearby_places",
            arguments: .object(["city": .string("Moscow")])
        )

        let result = await ToolExecutorClient.stubLive.execute(request)

        guard case let .failure(error) = result else {
            return XCTFail("Expected stub live executor to fail")
        }

        XCTAssertEqual(error.code, .inference(.toolExecutionUnavailable))
        XCTAssertEqual(error.details?.entries["tool_call_id"], request.toolCallID.uuidString)
        XCTAssertEqual(error.details?.entries["tool_name"], request.toolName)
        XCTAssertEqual(error.details?.entries["executor"], "stub_live")
    }

    func testLiveExecutesCurrentDateTimeTool() async {
        let fixedNow = Date(timeIntervalSince1970: 1_773_317_400)
        let fixedTimeZone = fixedTimeZone
        let request = ToolExecutionRequest(
            toolCallID: UUID(uuidString: "00000000-0000-0000-0000-000000000044")!,
            toolName: "current_date_time",
            arguments: .object([:])
        )

        let result = await ToolExecutorClient.live(
            now: { fixedNow },
            timeZone: { fixedTimeZone }
        ).execute(request)

        guard case let .success(output) = result else {
            return XCTFail("Expected current_date_time to succeed")
        }

        XCTAssertEqual(
            output,
            ToolExecutionResult(
                toolCallID: request.toolCallID,
                toolName: request.toolName,
                output: .string("2026-03-12 12:10")
            )
        )
    }

    func testLiveExecutesNearbyPlacesTool() async {
        let request = ToolExecutionRequest(
            toolCallID: UUID(uuidString: "00000000-0000-0000-0000-000000000046")!,
            toolName: "nearby_places",
            arguments: .object([
                "query": .string("coffee"),
                "category": .string("cafe")
            ])
        )

        let result = await ToolExecutorClient.live().execute(request)

        guard case let .success(output) = result else {
            return XCTFail("Expected location to succeed")
        }

        XCTAssertEqual(
            output,
            ToolExecutionResult(
                toolCallID: request.toolCallID,
                toolName: request.toolName,
                output: .object([
                    "status": .string("ok"),
                    "query": .string("coffee"),
                    "places": .array([
                        .object([
                            "name": .string("Central Park"),
                            "address": .string("New York, NY"),
                            "distance_meters": .number(180),
                            "category": .string("cafe")
                        ])
                    ])
                ])
            )
        )
    }

    func testLiveFailsOnUnexpectedLocationArguments() async {
        let request = ToolExecutionRequest(
            toolCallID: UUID(uuidString: "00000000-0000-0000-0000-000000000047")!,
            toolName: "nearby_places",
            arguments: .object(["city": .string("Moscow")])
        )

        let result = await ToolExecutorClient.live().execute(request)

        guard case let .failure(error) = result else {
            return XCTFail("Expected unexpected arguments to fail")
        }

        XCTAssertEqual(error.code, .inference(.toolExecutionInvalidInput))
        XCTAssertEqual(error.details?.entries["tool_call_id"], request.toolCallID.uuidString)
        XCTAssertEqual(error.details?.entries["tool_name"], request.toolName)
        XCTAssertEqual(error.details?.entries["reason"], "Unexpected argument 'city'. Allowed arguments: query, category.")
    }

    func testLiveFailsWhenNearbyPlacesQueryMissing() async {
        let request = ToolExecutionRequest(
            toolCallID: UUID(uuidString: "00000000-0000-0000-0000-000000000048")!,
            toolName: "nearby_places",
            arguments: .object([:])
        )

        let result = await ToolExecutorClient.live().execute(request)

        guard case let .failure(error) = result else {
            return XCTFail("Expected missing query arguments to fail")
        }

        XCTAssertEqual(error.code, .inference(.toolExecutionInvalidInput))
        XCTAssertEqual(error.details?.entries["tool_call_id"], request.toolCallID.uuidString)
        XCTAssertEqual(error.details?.entries["tool_name"], request.toolName)
        XCTAssertEqual(error.details?.entries["reason"], "Missing required argument 'query'.")
    }

    func testLiveFailsOnUnexpectedCurrentDateTimeArguments() async {
        let request = ToolExecutionRequest(
            toolCallID: UUID(uuidString: "00000000-0000-0000-0000-000000000045")!,
            toolName: "current_date_time",
            arguments: .object(["timeZone": .string("UTC")])
        )

        let result = await ToolExecutorClient.live().execute(request)

        guard case let .failure(error) = result else {
            return XCTFail("Expected unexpected arguments to fail")
        }

        XCTAssertEqual(error.code, .inference(.toolExecutionInvalidInput))
        XCTAssertEqual(error.details?.entries["tool_call_id"], request.toolCallID.uuidString)
        XCTAssertEqual(error.details?.entries["tool_name"], request.toolName)
        XCTAssertEqual(error.details?.entries["reason"], "This tool does not accept arguments.")
    }

    func testDependencyValueExecutesInjectedToolExecutor() async {
        let request = ToolExecutionRequest(
            toolCallID: UUID(uuidString: "00000000-0000-0000-0000-000000000099")!,
            toolName: "nearby_places",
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
