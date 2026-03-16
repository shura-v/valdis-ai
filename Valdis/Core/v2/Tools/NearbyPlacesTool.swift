import CoreLocation
import Dependencies
import Foundation
import Logging

enum NearbyPlacesTool: ClientTool {
    static let id = "nearby_places"
    static var name: String { LocalToolNames.nearbyPlaces }
    static let displayName = "Nearby Places"
    static let description = "Finds nearby places using the user's current location."
    static let isDeviceOnly = true
    static let inputSchema: JSONValue = .object([
        "type": .string("object"),
        "properties": .object([
            "query": .object([
                "type": .string("string"),
                "description": .string(
                    "What to look for nearby, for example coffee, pharmacy, grocery store, museum, park."
                )
            ]),
            "category": .object([
                "type": .string("string"),
                "description": .string(
                    "Optional place category hint that narrows the search, for example cafe, pharmacy, grocery, museum, park."
                )
            ]),
            "min_radius_meters": .object([
                "type": .string("number"),
                "description": .string(
                    "Optional minimum nearby radius in meters. Defaults to 0."
                )
            ]),
            "max_radius_meters": .object([
                "type": .string("number"),
                "description": .string(
                    "Optional maximum nearby radius in meters. Defaults to 1000."
                )
            ])
        ]),
        "required": .array([.string("query")]),
        "additionalProperties": .bool(false)
    ])
    static let executionPolicy = ToolExecutionPolicyDTO(timeout_seconds: 15)
    static func systemInstruction(context: ToolSystemInstructionContext) -> String? {
        """
        When calling this tool, category should be a concise English label such as "cafe", "grocery", "pharmacy", "park", "museum", or "gas_station". If you provide query, write it in the current system language of the OS (\(context.systemLanguageIdentifier)). Infer min_radius_meters and max_radius_meters from the user's request and the conversation context. Use a smaller nearby range when the user appears to be asking for places within walking distance, and a broader range when the user asks about nearby areas or neighborhoods. For nearby place results, answer in the configured language, keep place names recognizable, adapt address phrasing to the response language without changing factual address details, and do not invent details not present in the tool result.
        """
    }
    private static let logger = Logger(label: "NearbyPlacesTool")
    static let outputSchema: JSONValue = .object([
        "oneOf": .array([
            successOutputSchema(statusValues: [.string("ok"), .string("no_results")]),
            errorOutputSchema
        ])
    ])

    private struct Arguments {
        let query: String
        let category: String?
        let minRadiusMeters: Double
        let maxRadiusMeters: Double
    }

    static func execute(
        request: ToolExecutionRequest,
        context _: ToolExecutionContext
    ) async throws -> ToolExecutionOutcome {
        try await NearbyPlacesExecutor().execute(request: request)
    }

    static func neutralResult(request: ToolExecutionRequest) -> ToolExecutionResult {
        successResult(
            request: request,
            query: "",
            places: []
        )
    }

    static func isAvailable(
        in context: ToolAvailabilityContext
    ) -> Bool {
        context.locationAuthorizationStatus.allowsLocationToolExecution
    }

    private struct NearbyPlacesExecutor {
        @Dependency(\.currentLocation) private var currentLocation
        @Dependency(\.nearbyPlacesSearch) private var nearbyPlacesSearch

        func execute(request: ToolExecutionRequest) async throws -> ToolExecutionOutcome {
            var validatedArguments: Arguments?
            do {
                NearbyPlacesTool.logger.info(
                    "Validating nearby places arguments",
                    metadata: [
                        "toolCallId": .string(request.toolCallID.uuidString),
                        "toolName": .string(request.toolName)
                    ]
                )
                let arguments = try NearbyPlacesTool.validateArguments(
                    request.arguments,
                    toolCallID: request.toolCallID
                )
                validatedArguments = arguments
                NearbyPlacesTool.logger.info(
                    "Nearby places arguments validated",
                    metadata: [
                        "toolCallId": .string(request.toolCallID.uuidString),
                        "query": .string(arguments.query),
                        "category": .string(arguments.category ?? ""),
                        "minRadiusMeters": .stringConvertible(arguments.minRadiusMeters),
                        "maxRadiusMeters": .stringConvertible(arguments.maxRadiusMeters)
                    ]
                )

                NearbyPlacesTool.logger.info(
                    "Requesting current location fix for nearby places",
                    metadata: [
                        "toolCallId": .string(request.toolCallID.uuidString),
                        "query": .string(arguments.query),
                        "minRadiusMeters": .stringConvertible(arguments.minRadiusMeters),
                        "maxRadiusMeters": .stringConvertible(arguments.maxRadiusMeters)
                    ]
                )
                let origin = try await currentLocation.requestOneShotFix()
                NearbyPlacesTool.logger.info(
                    "Current location fix resolved for nearby places",
                    metadata: [
                        "toolCallId": .string(request.toolCallID.uuidString),
                        "latitude": .stringConvertible(origin.latitude),
                        "longitude": .stringConvertible(origin.longitude),
                        "horizontalAccuracy": .stringConvertible(origin.horizontalAccuracy)
                    ]
                )

                NearbyPlacesTool.logger.info(
                    "Starting nearby places search",
                    metadata: [
                        "toolCallId": .string(request.toolCallID.uuidString),
                        "query": .string(arguments.query),
                        "category": .string(arguments.category ?? ""),
                        "minRadiusMeters": .stringConvertible(arguments.minRadiusMeters),
                        "maxRadiusMeters": .stringConvertible(arguments.maxRadiusMeters)
                    ]
                )
                let places = try await nearbyPlacesSearch.search(
                    NearbyPlacesSearchRequest(
                        query: arguments.query,
                        category: arguments.category,
                        minRadiusMeters: arguments.minRadiusMeters,
                        maxRadiusMeters: arguments.maxRadiusMeters,
                        origin: origin
                    )
                )
                NearbyPlacesTool.logger.info(
                    "Nearby places search finished",
                    metadata: [
                        "toolCallId": .string(request.toolCallID.uuidString),
                        "query": .string(arguments.query),
                        "placeCount": .stringConvertible(places.count)
                    ]
                )
                return .success(
                    NearbyPlacesTool.successResult(
                        request: request,
                        query: arguments.query,
                        places: places
                    )
                )
            } catch let error as CLError {
                if error.code == .locationUnknown {
                    NearbyPlacesTool.logger.info(
                        "Nearby places location fix was unavailable; returning no results",
                        metadata: [
                            "toolCallId": .string(request.toolCallID.uuidString),
                            "toolName": .string(request.toolName)
                        ]
                    )
                    return .success(
                        NearbyPlacesTool.successResult(
                            request: request,
                            query: validatedArguments?.query ?? "",
                            places: []
                        )
                    )
                }
                return NearbyPlacesTool.classifyFailure(
                    request: request,
                    appError: NearbyPlacesTool.locationError(
                        error,
                        toolCallID: request.toolCallID
                    )
                )
            } catch let appError as AppError {
                NearbyPlacesTool.logger.error(
                    "Nearby places execution failed with app error",
                    metadata: [
                        "toolCallId": .string(request.toolCallID.uuidString),
                        "toolName": .string(request.toolName),
                        "appErrorCode": .string(appError.code.stableCode)
                    ]
                )
                return NearbyPlacesTool.classifyFailure(
                    request: request,
                    appError: NearbyPlacesTool.decorate(
                        appError: appError,
                        request: request
                    )
                )
            } catch is CancellationError {
                NearbyPlacesTool.logger.warning(
                    "Nearby places execution cancelled",
                    metadata: [
                        "toolCallId": .string(request.toolCallID.uuidString),
                        "toolName": .string(request.toolName)
                    ]
                )
                throw CancellationError()
            } catch {
                NearbyPlacesTool.logger.error(
                    "Nearby places execution failed with unexpected error",
                    metadata: [
                        "toolCallId": .string(request.toolCallID.uuidString),
                        "toolName": .string(request.toolName),
                        "error": .string(error.localizedDescription)
                    ]
                )
                return NearbyPlacesTool.classifyFailure(
                    request: request,
                    appError: AppError.from(error)
                )
            }
        }
    }

    private static func validateArguments(
        _ arguments: JSONValue,
        toolCallID: UUID
    ) throws -> Arguments {
        guard case let .object(object) = arguments else {
            throw invalidInput(
                toolCallID: toolCallID,
                reason: "Arguments must be a JSON object."
            )
        }

        let allowedKeys: Set<String> = ["query", "category", "min_radius_meters", "max_radius_meters"]
        if let unexpectedKey = object.keys.first(where: { allowedKeys.contains($0) == false }) {
            throw invalidInput(
                toolCallID: toolCallID,
                reason: "Unexpected argument '\(unexpectedKey)'. Allowed arguments: query, category, min_radius_meters, max_radius_meters."
            )
        }

        guard let queryValue = object["query"] else {
            throw invalidInput(
                toolCallID: toolCallID,
                reason: "Missing required argument 'query'."
            )
        }

        guard case let .string(rawQuery) = queryValue else {
            throw invalidInput(
                toolCallID: toolCallID,
                reason: "Argument 'query' must be a string."
            )
        }

        let query = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard query.isEmpty == false else {
            throw invalidInput(
                toolCallID: toolCallID,
                reason: "Argument 'query' must not be empty."
            )
        }

        var category: String?
        if let categoryValue = object["category"] {
            guard case let .string(rawCategory) = categoryValue else {
                throw invalidInput(
                    toolCallID: toolCallID,
                    reason: "Argument 'category' must be a string when provided."
                )
            }

            let normalizedCategory = rawCategory.trimmingCharacters(in: .whitespacesAndNewlines)
            guard normalizedCategory.isEmpty == false else {
                throw invalidInput(
                    toolCallID: toolCallID,
                    reason: "Argument 'category' must not be empty when provided."
                )
            }
            category = normalizedCategory
        }

        var minRadiusMeters = 0.0
        if let minRadiusValue = object["min_radius_meters"] {
            guard case let .number(rawMinRadius) = minRadiusValue else {
                throw invalidInput(
                    toolCallID: toolCallID,
                    reason: "Argument 'min_radius_meters' must be a number when provided."
                )
            }

            guard rawMinRadius >= 0 else {
                throw invalidInput(
                    toolCallID: toolCallID,
                    reason: "Argument 'min_radius_meters' must be greater than or equal to 0."
                )
            }

            minRadiusMeters = min(rawMinRadius, 50_000)
        }

        var maxRadiusMeters = 1_000.0
        if let maxRadiusValue = object["max_radius_meters"] {
            guard case let .number(rawMaxRadius) = maxRadiusValue else {
                throw invalidInput(
                    toolCallID: toolCallID,
                    reason: "Argument 'max_radius_meters' must be a number when provided."
                )
            }

            guard rawMaxRadius >= 0 else {
                throw invalidInput(
                    toolCallID: toolCallID,
                    reason: "Argument 'max_radius_meters' must be greater than or equal to 0."
                )
            }

            maxRadiusMeters = min(rawMaxRadius, 50_000)
        }

        guard minRadiusMeters <= maxRadiusMeters else {
            throw invalidInput(
                toolCallID: toolCallID,
                reason: "Argument 'min_radius_meters' must be less than or equal to 'max_radius_meters'."
            )
        }

        return Arguments(
            query: query,
            category: category,
            minRadiusMeters: minRadiusMeters,
            maxRadiusMeters: maxRadiusMeters
        )
    }

    static func recoverableFailureResult(
        request: ToolExecutionRequest,
        appError: AppError
    ) -> ToolExecutionResult {
        ToolExecutionResult(
            toolCallID: request.toolCallID,
            toolName: request.toolName,
            output: .object([
                "status": .string("error"),
                "error": .object([
                    "code": .string(appError.code.stableCode),
                    "message": .string(appError.userFacingMessage)
                ])
            ])
        )
    }

    static func classifyFailure(
        request: ToolExecutionRequest,
        appError: AppError
    ) -> ToolExecutionOutcome {
        switch appError.code {
        case .inference(.toolExecutionInvalidInput),
             .inference(.toolExecutionFailed),
             .network(.unreachable),
             .network(.timedOut),
             .location(.permissionDenied),
             .location(.unavailable),
             .location(.networkUnavailable),
             .inference(.toolExecutionTimedOut):
            .recoverable(
                result: recoverableFailureResult(
                    request: request,
                    appError: appError
                ),
                appError: appError
            )
        default:
            .failure(appError)
        }
    }

    private static func invalidInput(
        toolCallID: UUID,
        reason: String
    ) -> AppError {
        AppError(
            code: .inference(.toolExecutionInvalidInput),
            context: nil,
            details: AppErrorDetails([
                "tool_call_id": toolCallID.uuidString,
                "tool_name": name,
                "reason": reason
            ]),
            underlying: nil
        )
    }

    private static func decorate(
        appError: AppError,
        request: ToolExecutionRequest
    ) -> AppError {
        var details = appError.details?.entries ?? [:]
        details["tool_call_id"] = request.toolCallID.uuidString
        details["tool_name"] = request.toolName

        return AppError(
            code: appError.code,
            context: appError.context,
            details: AppErrorDetails(details),
            underlying: appError.underlying
        )
    }

    private static func successResult(
        request: ToolExecutionRequest,
        query: String,
        places: [NearbyPlacesSearchItem]
    ) -> ToolExecutionResult {
        let status = places.isEmpty ? "no_results" : "ok"
        return ToolExecutionResult(
            toolCallID: request.toolCallID,
            toolName: request.toolName,
            output: .object([
                "status": .string(status),
                "query": .string(query),
                "places": .array(places.map { place in
                    var object: [String: JSONValue] = [
                        "name": .string(place.name),
                        "distance_meters": .number(place.distanceMeters)
                    ]
                    if let address = place.address {
                        object["address"] = .string(address)
                    }
                    if let category = place.category {
                        object["category"] = .string(category)
                    }
                    return .object(object)
                })
            ])
        )
    }

    private static func locationError(
        _ error: CLError,
        toolCallID: UUID
    ) -> AppError {
        let code: AppErrorCode
        let reason: String
        switch error.code {
        case .denied:
            code = .location(.permissionDenied)
            reason = "location_permission_denied"
        case .network:
            code = .location(.networkUnavailable)
            reason = "location_network_unreachable"
        default:
            code = .location(.unavailable)
            reason = "location_unavailable"
        }

        return AppError(
            code: code,
            context: nil,
            details: AppErrorDetails([
                "tool_call_id": toolCallID.uuidString,
                "tool_name": name,
                "reason": reason
            ]),
            underlying: AppErrorUnderlying(
                domain: String(describing: CLError.self),
                code: error.errorCode,
                description: error.localizedDescription
            )
        )
    }

    private static func successOutputSchema(statusValues: [JSONValue]) -> JSONValue {
        .object([
            "type": .string("object"),
            "properties": .object([
                "status": .object([
                    "type": .string("string"),
                    "enum": .array(statusValues),
                    "description": .string("Nearby places lookup result status.")
                ]),
                "query": .object([
                    "type": .string("string"),
                    "description": .string("Normalized query used for nearby search.")
                ]),
                "places": .object([
                    "type": .string("array"),
                    "items": .object([
                        "type": .string("object"),
                        "properties": .object([
                            "name": .object([
                                "type": .string("string"),
                                "description": .string("Place display name.")
                            ]),
                            "address": .object([
                                "type": .string("string"),
                                "description": .string("Human-readable place address.")
                            ]),
                            "distance_meters": .object([
                                "type": .string("number"),
                                "description": .string("Approximate distance from current location in meters.")
                            ]),
                            "category": .object([
                                "type": .string("string"),
                                "description": .string("Optional place category hint.")
                            ])
                        ]),
                        "required": .array([
                            .string("name"),
                            .string("distance_meters")
                        ]),
                        "additionalProperties": .bool(false)
                    ])
                ])
            ]),
            "required": .array([
                .string("status"),
                .string("query"),
                .string("places")
            ]),
            "additionalProperties": .bool(false)
        ])
    }

    private static let errorOutputSchema: JSONValue = .object([
        "type": .string("object"),
        "properties": .object([
            "status": .object([
                "type": .string("string"),
                "enum": .array([.string("error")]),
                "description": .string("Nearby places lookup recoverable failure status.")
            ]),
            "error": .object([
                "type": .string("object"),
                "properties": .object([
                    "code": .object([
                        "type": .string("string"),
                        "description": .string("Stable scoped error code.")
                    ]),
                    "message": .object([
                        "type": .string("string"),
                        "description": .string("User-facing error message.")
                    ])
                ]),
                "required": .array([
                    .string("code"),
                    .string("message")
                ]),
                "additionalProperties": .bool(false)
            ])
        ]),
        "required": .array([
            .string("status"),
            .string("error")
        ]),
        "additionalProperties": .bool(false)
    ])
}
