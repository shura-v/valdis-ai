import CoreLocation
import Dependencies
import Foundation

enum NearbyPlacesTool: ClientTool {
    static let id = "nearby_places"
    static var name: String { LocalToolNames.nearbyPlaces }
    static let displayName = "Nearby Places"
    static let description = "Finds nearby places using the user's current location."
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
            ])
        ]),
        "required": .array([.string("query")]),
        "additionalProperties": .bool(false)
    ])
    static let executionPolicy = ToolExecutionPolicyDTO(timeout_seconds: 15)
    static let systemInstruction: String? = """
    For nearby place results, answer in the configured language, keep place names recognizable, adapt address wording when helpful, and do not invent details not present in the tool result.
    """
    static let outputSchema: JSONValue = .object([
        "oneOf": .array([
            successOutputSchema(statusValues: [.string("ok"), .string("no_results")]),
            errorOutputSchema
        ])
    ])

    private struct Arguments {
        let query: String
        let category: String?
    }

    static func execute(
        request: ToolExecutionRequest,
        context _: ToolExecutionContext
    ) async throws -> ToolExecutionOutcome {
        try await NearbyPlacesExecutor().execute(request: request)
    }

    static func isAvailable(
        in context: ToolAvailabilityContext
    ) -> Bool {
        context.locationAuthorizationStatus.allowsLocationToolExecution
    }

    private struct NearbyPlacesExecutor {
        @Dependency(\.currentLocation) private var currentLocation

        func execute(request: ToolExecutionRequest) async throws -> ToolExecutionOutcome {
            do {
                _ = try NearbyPlacesTool.validateArguments(
                    request.arguments,
                    toolCallID: request.toolCallID
                )
                _ = try await currentLocation.requestOneShotFix()
                return NearbyPlacesTool.classifyFailure(
                    request: request,
                    appError: NearbyPlacesTool.unimplemented(
                        toolCallID: request.toolCallID
                    )
                )
            } catch let error as CLError {
                return NearbyPlacesTool.classifyFailure(
                    request: request,
                    appError: NearbyPlacesTool.locationError(
                        error,
                        toolCallID: request.toolCallID
                    )
                )
            } catch let appError as AppError {
                return NearbyPlacesTool.classifyFailure(
                    request: request,
                    appError: appError
                )
            } catch is CancellationError {
                throw CancellationError()
            } catch {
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

        let allowedKeys: Set<String> = ["query", "category"]
        if let unexpectedKey = object.keys.first(where: { allowedKeys.contains($0) == false }) {
            throw invalidInput(
                toolCallID: toolCallID,
                reason: "Unexpected argument '\(unexpectedKey)'. Allowed arguments: query, category."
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

        return Arguments(query: query, category: category)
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
        case .location(.permissionDenied),
             .location(.unavailable),
             .location(.networkUnavailable),
             .inference(.toolExecutionNotReady),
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

    private static func unimplemented(toolCallID: UUID) -> AppError {
        AppError(
            code: .inference(.toolExecutionNotReady),
            context: nil,
            details: AppErrorDetails([
                "tool_call_id": toolCallID.uuidString,
                "tool_name": name,
                "reason": "nearby_search_unimplemented"
            ]),
            underlying: nil
        )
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
                            .string("address"),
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
