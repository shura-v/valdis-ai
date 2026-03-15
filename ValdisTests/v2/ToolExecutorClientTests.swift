import CoreLocation
import Dependencies
import XCTest
@testable import Valdis

final class ToolExecutorClientTests: XCTestCase {
    private let fixedTimeZone = TimeZone(secondsFromGMT: 0)!

    func testNearbyPlacesOutputSchemaIncludesExplicitErrorVariant() {
        guard
            case let .object(root) = NearbyPlacesTool.outputSchema,
            case let .array(variants)? = root["oneOf"]
        else {
            return XCTFail("Expected nearby_places output schema to use oneOf variants")
        }

        let hasErrorVariant = variants.contains { variant in
            guard
                case let .object(schema) = variant,
                case let .object(properties)? = schema["properties"],
                case let .object(status)? = properties["status"],
                case let .array(enumValues)? = status["enum"]
            else {
                return false
            }

            return enumValues == [.string("error")]
        }

        XCTAssertTrue(hasErrorVariant)
    }

    func testNearbyPlacesDefinitionUsesFifteenSecondTimeout() {
        XCTAssertEqual(
            ClientToolRegistry.nearbyPlaces.executionPolicy.timeout_seconds,
            15
        )
    }

    func testNoopReturnsToolExecutionUnavailableAppError() async throws {
        let request = ToolExecutionRequest(
            toolCallID: UUID(uuidString: "00000000-0000-0000-0000-000000000042")!,
            toolName: NearbyPlacesTool.name,
            arguments: .object([:])
        )

        let result = try await ToolExecutorClient.noop.execute(request)

        guard case let .failure(error) = result else {
            return XCTFail("Expected noop executor to fail")
        }

        XCTAssertEqual(error.code, .inference(.toolExecutionUnavailable))
        XCTAssertEqual(error.details?.entries["tool_call_id"], request.toolCallID.uuidString)
        XCTAssertEqual(error.details?.entries["tool_name"], NearbyPlacesTool.name)
    }

    func testStubLiveReturnsTypedUnavailableError() async throws {
        let request = ToolExecutionRequest(
            toolCallID: UUID(uuidString: "00000000-0000-0000-0000-000000000043")!,
            toolName: NearbyPlacesTool.name,
            arguments: .object(["city": .string("Moscow")])
        )

        let result = try await ToolExecutorClient.stubLive.execute(request)

        guard case let .failure(error) = result else {
            return XCTFail("Expected stub live executor to fail")
        }

        XCTAssertEqual(error.code, .inference(.toolExecutionUnavailable))
        XCTAssertEqual(error.details?.entries["tool_call_id"], request.toolCallID.uuidString)
        XCTAssertEqual(error.details?.entries["tool_name"], request.toolName)
        XCTAssertEqual(error.details?.entries["executor"], "stub_live")
    }

    func testLiveExecutesCurrentDateTimeTool() async throws {
        let fixedNow = Date(timeIntervalSince1970: 1_773_317_400)
        let fixedTimeZone = fixedTimeZone
        let request = ToolExecutionRequest(
            toolCallID: UUID(uuidString: "00000000-0000-0000-0000-000000000044")!,
            toolName: CurrentDateTimeTool.name,
            arguments: .object([:])
        )

        let result = try await ToolExecutorClient.live(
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

    func testLiveNearbyPlacesReturnsRecoverableErrorUntilSearchIsImplemented() async throws {
        let request = ToolExecutionRequest(
            toolCallID: UUID(uuidString: "00000000-0000-0000-0000-000000000046")!,
            toolName: NearbyPlacesTool.name,
            arguments: .object([
                "query": .string("coffee"),
                "category": .string("cafe")
            ])
        )

        let result = try await withDependencies {
            $0.currentLocation = CurrentLocationClient(
                requestOneShotFix: {
                    CurrentLocationFix(
                        latitude: 55.7558,
                        longitude: 37.6176,
                        horizontalAccuracy: 25
                    )
                }
            )
        } operation: {
            try await ToolExecutorClient.live().execute(request)
        }

        guard case let .recoverable(output, error) = result else {
            return XCTFail("Expected nearby_places to return a recoverable not-ready error")
        }

        XCTAssertEqual(
            error.code,
            .inference(.toolExecutionNotReady)
        )
        XCTAssertEqual(error.details?.entries["reason"], "nearby_search_unimplemented")
        XCTAssertEqual(
            output.output,
            .object([
                "status": .string("error"),
                "error": .object([
                    "code": .string(AppErrorCode.inference(.toolExecutionNotReady).stableCode),
                    "message": .string("This tool isn't available yet. Try again without this tool for now.")
                ])
            ])
        )
    }

    func testLiveNearbyPlacesRequestsCurrentLocationFix() async throws {
        let request = ToolExecutionRequest(
            toolCallID: UUID(uuidString: "00000000-0000-0000-0000-000000000142")!,
            toolName: NearbyPlacesTool.name,
            arguments: .object([
                "query": .string("coffee")
            ])
        )
        let didRequestFix = LockIsolated(false)

        let result = try await withDependencies {
            $0.currentLocation = CurrentLocationClient(
                requestOneShotFix: {
                    didRequestFix.setValue(true)
                    return CurrentLocationFix(
                        latitude: 55.7558,
                        longitude: 37.6176,
                        horizontalAccuracy: 15
                    )
                }
            )
        } operation: {
            try await ToolExecutorClient.live().execute(request)
        }

        guard case let .recoverable(output, error) = result else {
            return XCTFail("Expected nearby_places to remain recoverable after requesting location")
        }

        XCTAssertEqual(error.code, .inference(.toolExecutionNotReady))
        XCTAssertEqual(error.details?.entries["reason"], "nearby_search_unimplemented")
        XCTAssertTrue(didRequestFix.value)
        XCTAssertEqual(
            output.output,
            .object([
                "status": .string("error"),
                "error": .object([
                    "code": .string(AppErrorCode.inference(.toolExecutionNotReady).stableCode),
                    "message": .string("This tool isn't available yet. Try again without this tool for now.")
                ])
            ])
        )
    }

    func testLiveFailsOnUnexpectedLocationArguments() async throws {
        let request = ToolExecutionRequest(
            toolCallID: UUID(uuidString: "00000000-0000-0000-0000-000000000047")!,
            toolName: NearbyPlacesTool.name,
            arguments: .object(["city": .string("Moscow")])
        )

        let result = try await withDependencies {
            $0.currentLocation = CurrentLocationClient(
                requestOneShotFix: {
                    CurrentLocationFix(
                        latitude: 55.7558,
                        longitude: 37.6176,
                        horizontalAccuracy: 25
                    )
                }
            )
        } operation: {
            try await ToolExecutorClient.live().execute(request)
        }

        guard case let .failure(error) = result else {
            return XCTFail("Expected unexpected arguments to fail")
        }

        XCTAssertEqual(error.code, .inference(.toolExecutionInvalidInput))
        XCTAssertEqual(error.details?.entries["tool_call_id"], request.toolCallID.uuidString)
        XCTAssertEqual(error.details?.entries["tool_name"], request.toolName)
        XCTAssertEqual(error.details?.entries["reason"], "Unexpected argument 'city'. Allowed arguments: query, category.")
    }

    func testLiveFailsWhenNearbyPlacesQueryMissing() async throws {
        let request = ToolExecutionRequest(
            toolCallID: UUID(uuidString: "00000000-0000-0000-0000-000000000048")!,
            toolName: NearbyPlacesTool.name,
            arguments: .object([:])
        )

        let result = try await withDependencies {
            $0.currentLocation = CurrentLocationClient(
                requestOneShotFix: {
                    CurrentLocationFix(
                        latitude: 55.7558,
                        longitude: 37.6176,
                        horizontalAccuracy: 25
                    )
                }
            )
        } operation: {
            try await ToolExecutorClient.live().execute(request)
        }

        guard case let .failure(error) = result else {
            return XCTFail("Expected missing query arguments to fail")
        }

        XCTAssertEqual(error.code, .inference(.toolExecutionInvalidInput))
        XCTAssertEqual(error.details?.entries["tool_call_id"], request.toolCallID.uuidString)
        XCTAssertEqual(error.details?.entries["tool_name"], request.toolName)
        XCTAssertEqual(error.details?.entries["reason"], "Missing required argument 'query'.")
    }

    func testLiveFailsWhenCurrentLocationPermissionDenied() async throws {
        let request = ToolExecutionRequest(
            toolCallID: UUID(uuidString: "00000000-0000-0000-0000-000000000150")!,
            toolName: NearbyPlacesTool.name,
            arguments: .object([
                "query": .string("coffee")
            ])
        )

        let result = try await withDependencies {
            $0.currentLocation = CurrentLocationClient(
                requestOneShotFix: {
                    throw CLError(.denied)
                }
            )
        } operation: {
            try await ToolExecutorClient.live().execute(request)
        }

        guard case let .recoverable(output, error) = result else {
            return XCTFail("Expected current location permission denied to stay recoverable")
        }

        XCTAssertEqual(error.code, .location(.permissionDenied))
        XCTAssertEqual(error.details?.entries["tool_call_id"], request.toolCallID.uuidString)
        XCTAssertEqual(error.details?.entries["tool_name"], request.toolName)
        XCTAssertEqual(error.details?.entries["reason"], "location_permission_denied")
        XCTAssertEqual(
            output.output,
            .object([
                "status": .string("error"),
                "error": .object([
                    "code": .string(AppErrorCode.location(.permissionDenied).stableCode),
                    "message": .string("Location access is denied. Allow location access and try again.")
                ])
            ])
        )
    }

    func testLiveFailsWhenCurrentLocationUnavailable() async throws {
        let request = ToolExecutionRequest(
            toolCallID: UUID(uuidString: "00000000-0000-0000-0000-000000000151")!,
            toolName: NearbyPlacesTool.name,
            arguments: .object([
                "query": .string("coffee")
            ])
        )

        let result = try await withDependencies {
            $0.currentLocation = CurrentLocationClient(
                requestOneShotFix: {
                    throw CLError(.locationUnknown)
                }
            )
        } operation: {
            try await ToolExecutorClient.live().execute(request)
        }

        guard case let .recoverable(output, error) = result else {
            return XCTFail("Expected missing current location fix to stay recoverable")
        }

        XCTAssertEqual(error.code, .location(.unavailable))
        XCTAssertEqual(error.details?.entries["tool_call_id"], request.toolCallID.uuidString)
        XCTAssertEqual(error.details?.entries["tool_name"], request.toolName)
        XCTAssertEqual(error.details?.entries["reason"], "location_unavailable")
        XCTAssertEqual(
            output.output,
            .object([
                "status": .string("error"),
                "error": .object([
                    "code": .string(AppErrorCode.location(.unavailable).stableCode),
                    "message": .string("Current location is unavailable. Check location services and try again.")
                ])
            ])
        )
    }

    func testLiveFailsWhenCurrentLocationNetworkUnavailable() async throws {
        let request = ToolExecutionRequest(
            toolCallID: UUID(uuidString: "00000000-0000-0000-0000-000000000152")!,
            toolName: NearbyPlacesTool.name,
            arguments: .object([
                "query": .string("coffee")
            ])
        )

        let result = try await withDependencies {
            $0.currentLocation = CurrentLocationClient(
                requestOneShotFix: {
                    throw CLError(.network)
                }
            )
        } operation: {
            try await ToolExecutorClient.live().execute(request)
        }

        guard case let .recoverable(output, error) = result else {
            return XCTFail("Expected current location network failure to stay recoverable")
        }

        XCTAssertEqual(error.code, .location(.networkUnavailable))
        XCTAssertEqual(error.details?.entries["tool_call_id"], request.toolCallID.uuidString)
        XCTAssertEqual(error.details?.entries["tool_name"], request.toolName)
        XCTAssertEqual(error.details?.entries["reason"], "location_network_unreachable")
        XCTAssertEqual(
            output.output,
            .object([
                "status": .string("error"),
                "error": .object([
                    "code": .string(AppErrorCode.location(.networkUnavailable).stableCode),
                    "message": .string("Location services couldn't reach the network. Check your connection and try again.")
                ])
            ])
        )
    }

    func testLiveFailsOnUnexpectedCurrentDateTimeArguments() async throws {
        let request = ToolExecutionRequest(
            toolCallID: UUID(uuidString: "00000000-0000-0000-0000-000000000045")!,
            toolName: CurrentDateTimeTool.name,
            arguments: .object(["timeZone": .string("UTC")])
        )

        let result = try await ToolExecutorClient.live().execute(request)

        guard case let .failure(error) = result else {
            return XCTFail("Expected unexpected arguments to fail")
        }

        XCTAssertEqual(error.code, .inference(.toolExecutionInvalidInput))
        XCTAssertEqual(error.details?.entries["tool_call_id"], request.toolCallID.uuidString)
        XCTAssertEqual(error.details?.entries["tool_name"], request.toolName)
        XCTAssertEqual(error.details?.entries["reason"], "This tool does not accept arguments.")
    }

    func testDependencyValueExecutesInjectedToolExecutor() async throws {
        let request = ToolExecutionRequest(
            toolCallID: UUID(uuidString: "00000000-0000-0000-0000-000000000099")!,
            toolName: NearbyPlacesTool.name,
            arguments: .object(["city": .string("Moscow")])
        )
        let expected = ToolExecutionResult(
            toolCallID: request.toolCallID,
            toolName: request.toolName,
            output: .object(["city": .string("Moscow"), "country": .string("RU")])
        )

        let result = try await withDependencies {
            $0.toolExecutor = ToolExecutorClient(
                execute: { incoming in
                    XCTAssertEqual(incoming, request)
                    return .success(expected)
                }
            )
        } operation: {
            let probe = ToolExecutorProbe()
            return try await probe.run(request)
        }

        XCTAssertEqual(result, .success(expected))
    }

    func testLiveNearbyPlacesPropagatesCancellationFromCurrentLocation() async {
        let request = ToolExecutionRequest(
            toolCallID: UUID(uuidString: "00000000-0000-0000-0000-000000000153")!,
            toolName: NearbyPlacesTool.name,
            arguments: .object([
                "query": .string("coffee")
            ])
        )

        do {
            _ = try await withDependencies {
                $0.currentLocation = CurrentLocationClient(
                    requestOneShotFix: {
                        throw CancellationError()
                    }
                )
            } operation: {
                try await ToolExecutorClient.live().execute(request)
            }
            XCTFail("Expected nearby_places cancellation to propagate")
        } catch is CancellationError {
        } catch {
            XCTFail("Expected CancellationError, got \(error)")
        }
    }
}

private struct ToolExecutorProbe {
    @Dependency(\.toolExecutor) private var toolExecutor

    func run(_ request: ToolExecutionRequest) async throws -> ToolExecutionOutcome {
        try await toolExecutor.execute(request)
    }
}
