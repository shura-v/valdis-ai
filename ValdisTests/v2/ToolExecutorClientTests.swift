import CoreLocation
import Dependencies
import MapKit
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

    func testWebSearchDefinitionSchemaAndInstructionWiring() {
        let definition = ClientToolRegistry.webSearch.definition(
            enabled: true,
            systemInstructionContext: ToolSystemInstructionContext(systemLanguageIdentifier: "ru-RU")
        )

        XCTAssertEqual(definition.id, "web_search")
        XCTAssertEqual(definition.name, "app_web_search")
        XCTAssertEqual(definition.display_name, "Web Search")
        XCTAssertTrue(definition.enabled)
        XCTAssertFalse(definition.is_device_only)
        XCTAssertEqual(definition.execution_policy.timeout_seconds, 20)
        XCTAssertTrue(definition.description.contains("Searches the web"))
        XCTAssertTrue(definition.system_instruction?.contains("You must use the app_web_search tool") == true)
        XCTAssertTrue(definition.system_instruction?.contains("current, recent, latest, source-backed") == true)
        XCTAssertTrue(definition.system_instruction?.contains("use the date/time tool first when available") == true)
        XCTAssertTrue(definition.system_instruction?.contains("Never answer these questions without tool results") == true)
        XCTAssertFalse(definition.system_instruction?.contains("current_date_time") == true)

        guard
            case let .object(inputSchema) = definition.input_schema,
            case let .object(properties)? = inputSchema["properties"],
            case let .array(required)? = inputSchema["required"],
            case let .object(querySchema)? = properties["query"],
            case let .object(resultLimitSchema)? = properties["result_limit"]
        else {
            return XCTFail("Expected web_search input schema to expose query and result_limit")
        }

        XCTAssertEqual(querySchema["type"], .string("string"))
        XCTAssertEqual(resultLimitSchema["type"], .string("number"))
        XCTAssertEqual(required, [.string("query")])
        XCTAssertEqual(inputSchema["additionalProperties"], .bool(false))

        guard
            case let .object(outputSchema) = WebSearchTool.outputSchema,
            case let .array(variants)? = outputSchema["oneOf"]
        else {
            return XCTFail("Expected web_search output schema to use oneOf variants")
        }

        let statusValues = variants.compactMap { variant -> [JSONValue]? in
            guard
                case let .object(schema) = variant,
                case let .object(properties)? = schema["properties"],
                case let .object(status)? = properties["status"],
                case let .array(enumValues)? = status["enum"]
            else {
                return nil
            }
            return enumValues
        }

        XCTAssertTrue(statusValues.contains([.string("ok"), .string("no_results")]))
        XCTAssertTrue(statusValues.contains([.string("error")]))
    }

    func testLocalToolRuntimeNamesUseSnakeCase() {
        XCTAssertEqual(CurrentDateTimeTool.id, "current_date_time")
        XCTAssertEqual(NearbyPlacesTool.id, "nearby_places")
        XCTAssertEqual(CurrentDateTimeTool.name, "app_current_date_time")
        XCTAssertEqual(NearbyPlacesTool.name, "app_nearby_places")
        XCTAssertEqual(WebSearchTool.name, "app_web_search")
    }

    func testNearbyPlacesDefinitionUsesFifteenSecondTimeout() {
        XCTAssertEqual(
            ClientToolRegistry.nearbyPlaces.executionPolicy.timeout_seconds,
            15
        )
    }

    func testNearbyPlacesDefinitionExposesNaturalLanguageNearbyInstruction() {
        let instruction = ClientToolRegistry.nearbyPlaces.systemInstruction(
            context: ToolSystemInstructionContext(systemLanguageIdentifier: "ru-RU")
        )

        XCTAssertNotNil(instruction)
        XCTAssertFalse(instruction?.contains("prefer category-driven nearby search") == true)
        XCTAssertFalse(instruction?.contains("category as the primary signal") == true)
        XCTAssertTrue(instruction?.contains("category should be a concise English label") == true)
        XCTAssertTrue(instruction?.contains("If you provide query, write it in the current system language of the OS (ru-RU)") == true)
        XCTAssertTrue(instruction?.contains("\"cafe\"") == true)
        XCTAssertTrue(instruction?.contains("\"gas_station\"") == true)
        XCTAssertTrue(instruction?.contains("Infer min_radius_meters and max_radius_meters") == true)
        XCTAssertTrue(instruction?.contains("conversation context") == true)
        XCTAssertTrue(instruction?.contains("within walking distance") == true)
        XCTAssertTrue(instruction?.contains("nearby areas or neighborhoods") == true)
        XCTAssertTrue(instruction?.contains("adapt address phrasing to the response language") == true)
    }

    func testNearbyPlacesNormalizesApplePointOfInterestCategoryValues() {
        XCTAssertEqual(NearbyPlacesSearchClient.normalizedCategory(.cafe), "cafe")
        XCTAssertEqual(NearbyPlacesSearchClient.normalizedCategory(.museum), "museum")
        XCTAssertEqual(NearbyPlacesSearchClient.normalizedCategory(.foodMarket), "food_market")
        XCTAssertEqual(NearbyPlacesSearchClient.normalizedCategory(.evCharger), "ev_charger")
        XCTAssertEqual(NearbyPlacesSearchClient.normalizedCategory(.atm), "atm")
        XCTAssertNil(NearbyPlacesSearchClient.normalizedCategory(nil))
    }

    func testNearbyPlacesMapsSupportedEnglishCategoryLabelsToPointOfInterestCategories() {
        XCTAssertEqual(
            NearbyPlacesSearchClient.mappedPointOfInterestCategory(for: "cafe")?.rawValue,
            MKPointOfInterestCategory.cafe.rawValue
        )
        XCTAssertEqual(
            NearbyPlacesSearchClient.mappedPointOfInterestCategory(for: "grocery")?.rawValue,
            MKPointOfInterestCategory.foodMarket.rawValue
        )
        XCTAssertEqual(
            NearbyPlacesSearchClient.mappedPointOfInterestCategory(for: "pharmacy")?.rawValue,
            MKPointOfInterestCategory.pharmacy.rawValue
        )
        XCTAssertEqual(
            NearbyPlacesSearchClient.mappedPointOfInterestCategory(for: "park")?.rawValue,
            MKPointOfInterestCategory.park.rawValue
        )
        XCTAssertEqual(
            NearbyPlacesSearchClient.mappedPointOfInterestCategory(for: "museum")?.rawValue,
            MKPointOfInterestCategory.museum.rawValue
        )
        XCTAssertEqual(
            NearbyPlacesSearchClient.mappedPointOfInterestCategory(for: "food_market")?.rawValue,
            MKPointOfInterestCategory.foodMarket.rawValue
        )
        XCTAssertEqual(
            NearbyPlacesSearchClient.mappedPointOfInterestCategory(for: "gas_station")?.rawValue,
            MKPointOfInterestCategory.gasStation.rawValue
        )
        XCTAssertEqual(
            NearbyPlacesSearchClient.mappedPointOfInterestCategory(for: "atm")?.rawValue,
            MKPointOfInterestCategory.atm.rawValue
        )
        XCTAssertEqual(
            NearbyPlacesSearchClient.mappedPointOfInterestCategory(for: "public_transport")?.rawValue,
            MKPointOfInterestCategory.publicTransport.rawValue
        )
        XCTAssertNil(NearbyPlacesSearchClient.mappedPointOfInterestCategory(for: "interesting"))
        XCTAssertNil(NearbyPlacesSearchClient.mappedPointOfInterestCategory(for: nil))
    }

    func testNearbyPlacesSearchPlanRunsCategoryAndTextPathsWhenBothArePresent() {
        let plan = NearbyPlacesSearchClient.searchPlan(
            for: NearbyPlacesSearchRequest(
                query: "coffee nearby",
                category: "cafe",
                minRadiusMeters: 0,
                maxRadiusMeters: 1_000,
                origin: CurrentLocationFix(
                    latitude: 55.7558,
                    longitude: 37.6176,
                    horizontalAccuracy: 25
                )
            )
        )

        XCTAssertEqual(
            plan,
            [
                .pointsOfInterest(.cafe),
                .naturalLanguage("coffee nearby")
            ]
        )
    }

    func testNearbyPlacesSortsNormalizedItemsByDistance() {
        let sorted = NearbyPlacesSearchClient.sortByDistance([
            NearbyPlacesSearchItem(
                name: "Far",
                address: nil,
                distanceMeters: 500,
                category: "cafe"
            ),
            NearbyPlacesSearchItem(
                name: "Near",
                address: nil,
                distanceMeters: 120,
                category: "cafe"
            ),
            NearbyPlacesSearchItem(
                name: "Middle",
                address: nil,
                distanceMeters: 240,
                category: "cafe"
            )
        ])

        XCTAssertEqual(sorted.map(\.name), ["Near", "Middle", "Far"])
    }

    func testNearbyPlacesConcatenatesSixCategoryResultsAndFourQueryResults() {
        let categoryItems = (1...7).map { index in
            NearbyPlacesSearchItem(
                name: "Category \(index)",
                address: nil,
                distanceMeters: Double(index * 100),
                category: "cafe"
            )
        }
        let queryItems = (1...5).map { index in
            NearbyPlacesSearchItem(
                name: "Query \(index)",
                address: nil,
                distanceMeters: Double(index * 50),
                category: nil
            )
        }

        let concatenated = NearbyPlacesSearchClient.concatenateSearchResults(
            pointsOfInterestItems: categoryItems,
            naturalLanguageItems: queryItems
        )

        XCTAssertEqual(
            concatenated.map(\.name),
            [
                "Category 1",
                "Category 2",
                "Category 3",
                "Category 4",
                "Category 5",
                "Category 6",
                "Query 1",
                "Query 2",
                "Query 3",
                "Query 4"
            ]
        )
    }

    func testNearbyPlacesFinalizeSearchResultsReturnsPartialSuccessWhenOnePathFails() throws {
        let results = try NearbyPlacesSearchClient.finalizeSearchResults(
            pointsOfInterestAttempt: .init(
                strategy: "points_of_interest",
                items: [
                    NearbyPlacesSearchItem(
                        name: "Category 1",
                        address: nil,
                        distanceMeters: 100,
                        category: "park"
                    )
                ],
                error: nil
            ),
                naturalLanguageAttempt: .init(
                    strategy: "natural_language",
                    items: nil,
                    error: AppError(
                        code: .inference(.toolExecutionFailed),
                        context: nil,
                        details: AppErrorDetails(["reason": "nearby_search_failed"]),
                        underlying: nil
                    )
                )
        )

        XCTAssertEqual(results.map(\.name), ["Category 1"])
    }

    func testNearbyPlacesFinalizeSearchResultsThrowsOnlyWhenAllPathsFail() {
        XCTAssertThrowsError(
            try NearbyPlacesSearchClient.finalizeSearchResults(
                pointsOfInterestAttempt: .init(
                    strategy: "points_of_interest",
                    items: nil,
                    error: AppError(
                        code: .inference(.toolExecutionFailed),
                        context: nil,
                        details: AppErrorDetails(["reason": "nearby_search_failed"]),
                        underlying: nil
                    )
                ),
                naturalLanguageAttempt: .init(
                    strategy: "natural_language",
                    items: nil,
                    error: AppError(
                        code: .network(.timedOut),
                        context: nil,
                        details: AppErrorDetails(["reason": "nearby_search_timed_out"]),
                        underlying: nil
                    )
                )
            )
        ) { error in
            guard let appError = error as? AppError else {
                return XCTFail("Expected AppError")
            }
            XCTAssertEqual(appError.code, .inference(.toolExecutionFailed))
        }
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

    func testLiveUnknownToolNameReturnsActionableUnknownToolError() async throws {
        let request = ToolExecutionRequest(
            toolCallID: UUID(uuidString: "00000000-0000-0000-0000-000000000163")!,
            toolName: "app_current-date_time",
            arguments: .object([:])
        )

        let result = try await ToolExecutorClient.live().execute(request)

        guard case let .failure(error) = result else {
            return XCTFail("Expected unknown tool to fail")
        }

        XCTAssertEqual(error.code, .inference(.toolExecutionUnknown))
        XCTAssertEqual(
            error.userFacingMessage,
            "The model requested an unknown tool. Try again. If it keeps happening, disable tools or choose another model."
        )
        XCTAssertEqual(error.details?.entries["tool_call_id"], request.toolCallID.uuidString)
        XCTAssertEqual(error.details?.entries["tool_name"], request.toolName)
        XCTAssertEqual(
            error.details?.entries["available_tool_names"],
            ClientToolRegistry.allNames.sorted().joined(separator: ",")
        )
    }

    func testLiveRoutesUnknownToolNameToMCPCatalog() async throws {
        let request = ToolExecutionRequest(
            toolCallID: UUID(),
            toolName: "docs__search",
            arguments: .object([:])
        )
        let expected = ToolExecutionOutcome.success(
            ToolExecutionResult(toolCallID: request.toolCallID, toolName: "docs__search", output: .string("found"))
        )
        let catalogRequests = LockedValue<[ToolExecutionRequest]>([])
        let executor = ToolExecutorClient.live(
            mcpToolCatalog: .test(call: { request in
                catalogRequests.withValue { $0.append(request) }
                return request.toolName == "docs__search" ? expected : nil
            })
        )

        let mcpResult = try await executor.execute(request)
        let unknownResult = try await executor.execute(
            ToolExecutionRequest(toolCallID: UUID(), toolName: "missing", arguments: .object([:]))
        )

        XCTAssertEqual(mcpResult, expected)
        XCTAssertEqual(catalogRequests.get().map(\.toolName), ["docs__search", "missing"])
        guard case let .failure(error) = unknownResult else {
            return XCTFail("Expected a name unknown to the catalog to fail")
        }
        XCTAssertEqual(error.code, .inference(.toolExecutionUnknown))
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

    func testLiveNearbyPlacesReturnsStructuredSuccessResult() async throws {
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
            $0.nearbyPlacesSearch = NearbyPlacesSearchClient(
                search: { searchRequest in
                    XCTAssertEqual(searchRequest.query, "coffee")
                    XCTAssertEqual(searchRequest.category, "cafe")
                    XCTAssertEqual(searchRequest.minRadiusMeters, 0)
                    XCTAssertEqual(searchRequest.maxRadiusMeters, 1_000)
                    XCTAssertEqual(
                        searchRequest.origin,
                        CurrentLocationFix(
                            latitude: 55.7558,
                            longitude: 37.6176,
                            horizontalAccuracy: 25
                        )
                    )
                    return [
                        NearbyPlacesSearchItem(
                            name: "Skuratov Coffee",
                            address: "7 Tverskaya St",
                            distanceMeters: 180,
                            category: "cafe"
                        )
                    ]
                }
            )
        } operation: {
            try await ToolExecutorClient.live().execute(request)
        }

        guard case let .success(output) = result else {
            return XCTFail("Expected nearby_places to succeed")
        }

        XCTAssertEqual(
            output.output,
            .object([
                "status": .string("ok"),
                "query": .string("coffee"),
                "places": .array([
                    .object([
                        "name": .string("Skuratov Coffee"),
                        "address": .string("7 Tverskaya St"),
                        "distance_meters": .number(180),
                        "category": .string("cafe")
                    ])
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
        let didRequestSearch = LockIsolated(false)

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
            $0.nearbyPlacesSearch = NearbyPlacesSearchClient(
                search: { searchRequest in
                    XCTAssertEqual(searchRequest.minRadiusMeters, 0)
                    XCTAssertEqual(searchRequest.maxRadiusMeters, 1_000)
                    didRequestSearch.setValue(true)
                    return []
                }
            )
        } operation: {
            try await ToolExecutorClient.live().execute(request)
        }

        guard case let .success(output) = result else {
            return XCTFail("Expected nearby_places to succeed after requesting location")
        }

        XCTAssertTrue(didRequestFix.value)
        XCTAssertTrue(didRequestSearch.value)
        XCTAssertEqual(
            output.output,
            .object([
                "status": .string("no_results"),
                "query": .string("coffee"),
                "places": .array([])
            ])
        )
    }

    func testLiveNearbyPlacesOmitsAddressWhenSearchResultDoesNotHaveIt() async throws {
        let request = ToolExecutionRequest(
            toolCallID: UUID(uuidString: "00000000-0000-0000-0000-000000000143")!,
            toolName: NearbyPlacesTool.name,
            arguments: .object([
                "query": .string("museum")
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
            $0.nearbyPlacesSearch = NearbyPlacesSearchClient(
                search: { _ in
                    [
                        NearbyPlacesSearchItem(
                            name: "Garage Museum",
                            address: nil,
                            distanceMeters: 950,
                            category: "museum"
                        )
                    ]
                }
            )
        } operation: {
            try await ToolExecutorClient.live().execute(request)
        }

        guard case let .success(output) = result else {
            return XCTFail("Expected nearby_places to succeed without address")
        }

        XCTAssertEqual(
            output.output,
            .object([
                "status": .string("ok"),
                "query": .string("museum"),
                "places": .array([
                    .object([
                        "name": .string("Garage Museum"),
                        "distance_meters": .number(950),
                        "category": .string("museum")
                    ])
                ])
            ])
        )
    }

    func testLiveNearbyPlacesReturnsRecoverableInvalidInputForUnexpectedArguments() async throws {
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

        guard case let .recoverable(output, error) = result else {
            return XCTFail("Expected unexpected arguments to stay recoverable")
        }

        XCTAssertEqual(error.code, .inference(.toolExecutionInvalidInput))
        XCTAssertEqual(error.details?.entries["tool_call_id"], request.toolCallID.uuidString)
        XCTAssertEqual(error.details?.entries["tool_name"], request.toolName)
        XCTAssertEqual(
            error.details?.entries["reason"],
            "Unexpected argument 'city'. Allowed arguments: query, category, min_radius_meters, max_radius_meters."
        )
        XCTAssertEqual(
            output.output,
            .object([
                "status": .string("error"),
                "error": .object([
                    "code": .string(AppErrorCode.inference(.toolExecutionInvalidInput).stableCode),
                    "message": .string("Tool input is invalid. Review the tool arguments and try again.")
                ])
            ])
        )
    }

    func testLiveNearbyPlacesReturnsRecoverableInvalidInputWhenQueryMissing() async throws {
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

        guard case let .recoverable(output, error) = result else {
            return XCTFail("Expected missing query arguments to stay recoverable")
        }

        XCTAssertEqual(error.code, .inference(.toolExecutionInvalidInput))
        XCTAssertEqual(error.details?.entries["tool_call_id"], request.toolCallID.uuidString)
        XCTAssertEqual(error.details?.entries["tool_name"], request.toolName)
        XCTAssertEqual(error.details?.entries["reason"], "Missing required argument 'query'.")
        XCTAssertEqual(
            output.output,
            .object([
                "status": .string("error"),
                "error": .object([
                    "code": .string(AppErrorCode.inference(.toolExecutionInvalidInput).stableCode),
                    "message": .string("Tool input is invalid. Review the tool arguments and try again.")
                ])
            ])
        )
    }

    func testLiveNearbyPlacesReturnsRecoverableInvalidInputWhenQueryIsEmpty() async throws {
        let request = ToolExecutionRequest(
            toolCallID: UUID(uuidString: "00000000-0000-0000-0000-000000000049")!,
            toolName: NearbyPlacesTool.name,
            arguments: .object([
                "query": .string("   ")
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
            return XCTFail("Expected empty query to stay recoverable")
        }

        XCTAssertEqual(error.code, .inference(.toolExecutionInvalidInput))
        XCTAssertEqual(error.details?.entries["tool_call_id"], request.toolCallID.uuidString)
        XCTAssertEqual(error.details?.entries["tool_name"], request.toolName)
        XCTAssertEqual(error.details?.entries["reason"], "Argument 'query' must not be empty.")
        XCTAssertEqual(
            output.output,
            .object([
                "status": .string("error"),
                "error": .object([
                    "code": .string(AppErrorCode.inference(.toolExecutionInvalidInput).stableCode),
                    "message": .string("Tool input is invalid. Review the tool arguments and try again.")
                ])
            ])
        )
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

    func testLiveReturnsNoResultsWhenCurrentLocationIsUnknown() async throws {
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

        guard case let .success(output) = result else {
            return XCTFail("Expected unknown current location to produce no_results")
        }

        XCTAssertEqual(
            output.output,
            .object([
                "status": .string("no_results"),
                "query": .string("coffee"),
                "places": .array([])
            ])
        )
    }

    func testLiveNearbyPlacesPassesExplicitRadiusRangeToSearch() async throws {
        let request = ToolExecutionRequest(
            toolCallID: UUID(uuidString: "00000000-0000-0000-0000-000000000153")!,
            toolName: NearbyPlacesTool.name,
            arguments: .object([
                "query": .string("parks nearby"),
                "min_radius_meters": .number(100),
                "max_radius_meters": .number(2500)
            ])
        )

        let result = try await withDependencies {
            $0.currentLocation = CurrentLocationClient(
                requestOneShotFix: {
                    CurrentLocationFix(latitude: 10, longitude: 20, horizontalAccuracy: 15)
                }
            )
            $0.nearbyPlacesSearch = NearbyPlacesSearchClient(
                search: { searchRequest in
                    XCTAssertEqual(searchRequest.minRadiusMeters, 100)
                    XCTAssertEqual(searchRequest.maxRadiusMeters, 2_500)
                    return []
                }
            )
        } operation: {
            try await ToolExecutorClient.live().execute(request)
        }

        guard case let .success(output) = result else {
            return XCTFail("Expected nearby_places to succeed with explicit radius")
        }

        XCTAssertEqual(
            output.output,
            .object([
                "status": .string("no_results"),
                "query": .string("parks nearby"),
                "places": .array([])
            ])
        )
    }

    func testLiveNearbyPlacesReturnsRecoverableInvalidInputWhenMinRadiusIsNegative() async throws {
        let request = ToolExecutionRequest(
            toolCallID: UUID(uuidString: "00000000-0000-0000-0000-000000000154")!,
            toolName: NearbyPlacesTool.name,
            arguments: .object([
                "query": .string("coffee"),
                "min_radius_meters": .number(-1)
            ])
        )

        let result = try await ToolExecutorClient.live().execute(request)

        guard case let .recoverable(output, error) = result else {
            return XCTFail("Expected negative min radius to stay recoverable")
        }

        XCTAssertEqual(error.code, .inference(.toolExecutionInvalidInput))
        XCTAssertEqual(
            output.output,
            .object([
                "status": .string("error"),
                "error": .object([
                    "code": .string(AppErrorCode.inference(.toolExecutionInvalidInput).stableCode),
                    "message": .string("Tool input is invalid. Review the tool arguments and try again.")
                ])
            ])
        )
    }

    func testLiveNearbyPlacesReturnsRecoverableInvalidInputWhenMinRadiusExceedsMaxRadius() async throws {
        let request = ToolExecutionRequest(
            toolCallID: UUID(uuidString: "00000000-0000-0000-0000-000000000155")!,
            toolName: NearbyPlacesTool.name,
            arguments: .object([
                "query": .string("coffee"),
                "min_radius_meters": .number(2_000),
                "max_radius_meters": .number(1_000)
            ])
        )

        let result = try await ToolExecutorClient.live().execute(request)

        guard case let .recoverable(output, error) = result else {
            return XCTFail("Expected inverted radius range to stay recoverable")
        }

        XCTAssertEqual(error.code, .inference(.toolExecutionInvalidInput))
        XCTAssertEqual(
            output.output,
            .object([
                "status": .string("error"),
                "error": .object([
                    "code": .string(AppErrorCode.inference(.toolExecutionInvalidInput).stableCode),
                    "message": .string("Tool input is invalid. Review the tool arguments and try again.")
                ])
            ])
        )
    }

    func testNearbyPlacesSearchFiltersResultsOutsideRadius() {
        let filtered = NearbyPlacesSearchClient.sortByDistance([
            NearbyPlacesSearchItem(
                name: "Far",
                address: nil,
                distanceMeters: 7_802_230,
                category: nil
            ),
            NearbyPlacesSearchItem(
                name: "Near",
                address: nil,
                distanceMeters: 800,
                category: nil
            )
        ]).filter { $0.distanceMeters <= 1_000 }

        XCTAssertEqual(filtered.map(\.name), ["Near"])
    }

    func testNearbyPlacesPointsOfInterestPathFiltersResultsOutsideRadiusRange() {
        let filtered = NearbyPlacesSearchClient.filterItemsByRadius(
            [
                NearbyPlacesSearchItem(
                    name: "Too Near",
                    address: nil,
                    distanceMeters: 50,
                    category: "park"
                ),
                NearbyPlacesSearchItem(
                    name: "In Range",
                    address: nil,
                    distanceMeters: 420,
                    category: "park"
                ),
                NearbyPlacesSearchItem(
                    name: "Too Far",
                    address: nil,
                    distanceMeters: 1_500,
                    category: "park"
                )
            ],
            minRadiusMeters: 100,
            maxRadiusMeters: 1_000
        )

        XCTAssertEqual(filtered.map(\.name), ["In Range"])
    }

    func testNearbyPlacesNaturalLanguagePathFiltersResultsOutsideRadiusRange() {
        let filtered = NearbyPlacesSearchClient.filterItemsByRadius(
            [
                NearbyPlacesSearchItem(
                    name: "Too Near",
                    address: nil,
                    distanceMeters: 20,
                    category: nil
                ),
                NearbyPlacesSearchItem(
                    name: "In Range",
                    address: nil,
                    distanceMeters: 750,
                    category: nil
                ),
                NearbyPlacesSearchItem(
                    name: "Too Far",
                    address: nil,
                    distanceMeters: 2_500,
                    category: nil
                )
            ],
            minRadiusMeters: 100,
            maxRadiusMeters: 1_000
        )

        XCTAssertEqual(filtered.map(\.name), ["In Range"])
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

    func testLiveNearbyPlacesReturnsRecoverableNetworkFailureWhenSearchFails() async throws {
        let request = ToolExecutionRequest(
            toolCallID: UUID(uuidString: "00000000-0000-0000-0000-000000000156")!,
            toolName: NearbyPlacesTool.name,
            arguments: .object([
                "query": .string("park")
            ])
        )

        let result = try await withDependencies {
            $0.currentLocation = CurrentLocationClient(
                requestOneShotFix: {
                    CurrentLocationFix(latitude: 55.7558, longitude: 37.6176, horizontalAccuracy: 15)
                }
            )
            $0.nearbyPlacesSearch = NearbyPlacesSearchClient(
                search: { _ in
                    throw AppError(
                        code: .network(.unreachable),
                        context: nil,
                        details: AppErrorDetails(["reason": "nearby_search_failed"]),
                        underlying: nil
                    )
                }
            )
        } operation: {
            try await ToolExecutorClient.live().execute(request)
        }

        guard case let .recoverable(output, error) = result else {
            return XCTFail("Expected search failure to stay recoverable")
        }

        XCTAssertEqual(error.code, .network(.unreachable))
        XCTAssertEqual(
            output.output,
            .object([
                "status": .string("error"),
                "error": .object([
                    "code": .string(AppErrorCode.network(.unreachable).stableCode),
                    "message": .string("Can't reach the server. Check your connection and try again.")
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

    func testLiveNearbyPlacesReturnsRecoverableSearchFailure() async throws {
        let request = ToolExecutionRequest(
            toolCallID: UUID(uuidString: "00000000-0000-0000-0000-000000000154")!,
            toolName: NearbyPlacesTool.name,
            arguments: .object([
                "query": .string("coffee")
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
            $0.nearbyPlacesSearch = NearbyPlacesSearchClient(
                search: { _ in
                    throw AppError(
                        code: .inference(.toolExecutionFailed),
                        context: nil,
                        details: AppErrorDetails([
                            "reason": "nearby_search_failed"
                        ]),
                        underlying: nil
                    )
                }
            )
        } operation: {
            try await ToolExecutorClient.live().execute(request)
        }

        guard case let .recoverable(output, error) = result else {
            return XCTFail("Expected nearby_places search failure to stay recoverable")
        }

        XCTAssertEqual(error.code, .inference(.toolExecutionFailed))
        XCTAssertEqual(error.details?.entries["reason"], "nearby_search_failed")
        XCTAssertEqual(
            output.output,
            .object([
                "status": .string("error"),
                "error": .object([
                    "code": .string(AppErrorCode.inference(.toolExecutionFailed).stableCode),
                    "message": .string("Tool execution failed. Try again.")
                ])
            ])
        )
    }

    func testLiveWebSearchDispatchesThroughWebSearchClientAndMapsResults() async throws {
        let capturedRequest = LockIsolated<WebSearchRequest?>(nil)
        let request = ToolExecutionRequest(
            toolCallID: UUID(uuidString: "00000000-0000-0000-0000-000000000155")!,
            toolName: WebSearchTool.name,
            arguments: .object([
                "query": .string("  valdis search  "),
                "result_limit": .number(3)
            ])
        )

        let result = try await withDependencies {
            $0.webSearchClient = WebSearchClient(
                search: { request in
                    capturedRequest.setValue(request)
                    return [
                        WebSearchResult(
                            title: "Valdis",
                            url: "https://example.com/valdis",
                            snippet: "A useful result",
                            source: "Example",
                            date: "2026-06-18"
                        )
                    ]
                }
            )
        } operation: {
            try await ToolExecutorClient.live().execute(request)
        }

        XCTAssertEqual(
            capturedRequest.value,
            WebSearchRequest(query: "valdis search", resultLimit: 3)
        )
        XCTAssertEqual(
            result,
            .success(
                ToolExecutionResult(
                    toolCallID: request.toolCallID,
                    toolName: request.toolName,
                    output: .object([
                        "status": .string("ok"),
                        "query": .string("valdis search"),
                        "results": .array([
                            .object([
                                "title": .string("Valdis"),
                                "url": .string("https://example.com/valdis"),
                                "snippet": .string("A useful result"),
                                "source": .string("Example"),
                                "date": .string("2026-06-18")
                            ])
                        ])
                    ])
                )
            )
        )
    }

    func testLiveWebSearchMapsEmptyResultsToNoResults() async throws {
        let request = ToolExecutionRequest(
            toolCallID: UUID(uuidString: "00000000-0000-0000-0000-000000000156")!,
            toolName: WebSearchTool.name,
            arguments: .object([
                "query": .string("nothing to find")
            ])
        )

        let result = try await withDependencies {
            $0.webSearchClient = WebSearchClient(
                search: { request in
                    XCTAssertEqual(request, WebSearchRequest(query: "nothing to find", resultLimit: 5))
                    return []
                }
            )
        } operation: {
            try await ToolExecutorClient.live().execute(request)
        }

        XCTAssertEqual(
            result,
            .success(
                ToolExecutionResult(
                    toolCallID: request.toolCallID,
                    toolName: request.toolName,
                    output: .object([
                        "status": .string("no_results"),
                        "query": .string("nothing to find"),
                        "results": .array([])
                    ])
                )
            )
        )
    }

    func testLiveWebSearchReturnsRecoverableProviderFailure() async throws {
        let request = ToolExecutionRequest(
            toolCallID: UUID(uuidString: "00000000-0000-0000-0000-000000000157")!,
            toolName: WebSearchTool.name,
            arguments: .object([
                "query": .string("configured search")
            ])
        )
        let appError = AppError(
            code: .provider(.apiKeyMissing),
            context: nil,
            details: AppErrorDetails(["provider": WebSearchProviderKind.brave.rawValue]),
            underlying: nil
        )

        let result = try await withDependencies {
            $0.webSearchClient = WebSearchClient(
                search: { _ in
                    throw appError
                }
            )
        } operation: {
            try await ToolExecutorClient.live().execute(request)
        }

        guard case let .recoverable(output, error) = result else {
            return XCTFail("Expected web_search provider failure to stay recoverable")
        }

        XCTAssertEqual(error.code, .provider(.apiKeyMissing))
        XCTAssertEqual(error.details?.entries["tool_call_id"], request.toolCallID.uuidString)
        XCTAssertEqual(error.details?.entries["tool_name"], request.toolName)
        XCTAssertEqual(error.details?.entries["query"], "configured search")
        XCTAssertEqual(
            output.output,
            .object([
                "status": .string("error"),
                "query": .string("configured search"),
                "error": .object([
                    "code": .string(AppErrorCode.provider(.apiKeyMissing).stableCode),
                    "message": .string(appError.userFacingMessage)
                ])
            ])
        )
    }

    func testLiveWebSearchMapsRateLimitToRecoverableToolError() async throws {
        let request = ToolExecutionRequest(
            toolCallID: UUID(uuidString: "00000000-0000-0000-0000-000000000160")!,
            toolName: WebSearchTool.name,
            arguments: .object([
                "query": .string("rate limited search")
            ])
        )

        let result = try await withDependencies {
            $0.webSearchClient = WebSearchClient(
                search: { _ in
                    throw AppError.fromStatusCode(429)
                }
            )
        } operation: {
            try await ToolExecutorClient.live().execute(request)
        }

        guard case let .recoverable(output, error) = result else {
            return XCTFail("Expected web_search rate limit to stay recoverable")
        }

        let expectedError = AppError(code: .inference(.toolExecutionRateLimited))
        XCTAssertEqual(error.code, .inference(.toolExecutionRateLimited))
        XCTAssertEqual(error.details?.entries["tool_call_id"], request.toolCallID.uuidString)
        XCTAssertEqual(error.details?.entries["tool_name"], request.toolName)
        XCTAssertEqual(error.details?.entries["query"], "rate limited search")
        XCTAssertEqual(
            error.details?.entries["upstream_app_error_code"],
            AppErrorCode.inference(.rateLimited).stableCode
        )
        XCTAssertEqual(
            output.output,
            .object([
                "status": .string("error"),
                "query": .string("rate limited search"),
                "error": .object([
                    "code": .string(AppErrorCode.inference(.toolExecutionRateLimited).stableCode),
                    "message": .string(expectedError.userFacingMessage)
                ])
            ])
        )
    }

    func testLiveWebSearchMapsProviderBadRequestToRecoverableToolError() async throws {
        let request = ToolExecutionRequest(
            toolCallID: UUID(uuidString: "00000000-0000-0000-0000-000000000162")!,
            toolName: WebSearchTool.name,
            arguments: .object([
                "query": .string("provider rejected search")
            ])
        )

        let result = try await withDependencies {
            $0.webSearchClient = WebSearchClient(
                search: { _ in
                    throw AppError.fromStatusCode(400)
                }
            )
        } operation: {
            try await ToolExecutorClient.live().execute(request)
        }

        guard case let .recoverable(output, error) = result else {
            return XCTFail("Expected web_search provider bad request to stay recoverable")
        }

        let expectedError = AppError(code: .inference(.invalidRequest))
        XCTAssertEqual(error.code, .inference(.invalidRequest))
        XCTAssertEqual(
            output.output,
            .object([
                "status": .string("error"),
                "query": .string("provider rejected search"),
                "error": .object([
                    "code": .string(AppErrorCode.inference(.invalidRequest).stableCode),
                    "message": .string(expectedError.userFacingMessage)
                ])
            ])
        )
    }

    func testWebSearchClassifyFailurePreservesRequestQueryForExternalTimeout() {
        let request = ToolExecutionRequest(
            toolCallID: UUID(uuidString: "00000000-0000-0000-0000-000000000161")!,
            toolName: WebSearchTool.name,
            arguments: .object([
                "query": .string("  slow web search  ")
            ])
        )
        let appError = AppError(code: .inference(.toolExecutionTimedOut))

        let result = WebSearchTool.classifyFailure(
            request: request,
            appError: appError
        )

        guard case let .recoverable(output, error) = result else {
            return XCTFail("Expected external web_search timeout to stay recoverable")
        }

        XCTAssertEqual(error.code, .inference(.toolExecutionTimedOut))
        XCTAssertEqual(
            output.output,
            .object([
                "status": .string("error"),
                "query": .string("slow web search"),
                "error": .object([
                    "code": .string(AppErrorCode.inference(.toolExecutionTimedOut).stableCode),
                    "message": .string(appError.userFacingMessage)
                ])
            ])
        )
    }

    func testLiveWebSearchKeepsFatalFailurePath() async throws {
        let request = ToolExecutionRequest(
            toolCallID: UUID(uuidString: "00000000-0000-0000-0000-000000000159")!,
            toolName: WebSearchTool.name,
            arguments: .object([
                "query": .string("unavailable provider")
            ])
        )

        let result = try await withDependencies {
            $0.webSearchClient = WebSearchClient(
                search: { _ in
                    throw AppError(code: .provider(.unavailable))
                }
            )
        } operation: {
            try await ToolExecutorClient.live().execute(request)
        }

        guard case let .failure(error) = result else {
            return XCTFail("Expected fatal web_search failure to stay on failure path")
        }

        XCTAssertEqual(error.code, .provider(.unavailable))
        XCTAssertEqual(error.details?.entries["tool_call_id"], request.toolCallID.uuidString)
        XCTAssertEqual(error.details?.entries["tool_name"], request.toolName)
        XCTAssertEqual(error.details?.entries["query"], "unavailable provider")
    }

    func testLiveWebSearchPropagatesCancellation() async {
        let request = ToolExecutionRequest(
            toolCallID: UUID(uuidString: "00000000-0000-0000-0000-000000000158")!,
            toolName: WebSearchTool.name,
            arguments: .object([
                "query": .string("cancelled search")
            ])
        )

        do {
            _ = try await withDependencies {
                $0.webSearchClient = WebSearchClient(
                    search: { _ in
                        throw CancellationError()
                    }
                )
            } operation: {
                try await ToolExecutorClient.live().execute(request)
            }
            XCTFail("Expected web_search cancellation to propagate")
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
