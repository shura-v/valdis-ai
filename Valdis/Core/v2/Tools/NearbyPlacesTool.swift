import Foundation

enum NearbyPlacesTool {
    static let name = "nearby_places"
    static let outputSchema: JSONValue = .object([
        "type": .string("object"),
        "properties": .object([
            "status": .object([
                "type": .string("string"),
                "enum": .array([.string("ok"), .string("no_results")]),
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

    private enum ExecutionError: Error {
        case appError(AppError)
    }

    private struct Arguments {
        let query: String
        let category: String?
    }

    static func execute(
        request: ToolExecutionRequest
    ) async -> ToolExecutionOutcome {
        do {
            let arguments = try validateArguments(request.arguments, toolCallID: request.toolCallID)
            return .success(
                ToolExecutionResult(
                    toolCallID: request.toolCallID,
                    toolName: request.toolName,
                    output: makeStructuredStubOutput(
                        query: arguments.query,
                        category: arguments.category
                    )
                )
            )
        } catch let ExecutionError.appError(appError) {
            return .failure(appError)
        } catch {
            return .failure(AppError.from(error))
        }
    }

    private static func validateArguments(
        _ arguments: JSONValue,
        toolCallID: UUID
    ) throws -> Arguments {
        guard case let .object(object) = arguments else {
            throw ExecutionError.appError(
                invalidInput(
                    toolCallID: toolCallID,
                    reason: "Arguments must be a JSON object."
                )
            )
        }

        let allowedKeys: Set<String> = ["query", "category"]
        if let unexpectedKey = object.keys.first(where: { allowedKeys.contains($0) == false }) {
            throw ExecutionError.appError(
                invalidInput(
                    toolCallID: toolCallID,
                    reason: "Unexpected argument '\(unexpectedKey)'. Allowed arguments: query, category."
                )
            )
        }

        guard let queryValue = object["query"] else {
            throw ExecutionError.appError(
                invalidInput(
                    toolCallID: toolCallID,
                    reason: "Missing required argument 'query'."
                )
            )
        }

        guard case let .string(rawQuery) = queryValue else {
            throw ExecutionError.appError(
                invalidInput(
                    toolCallID: toolCallID,
                    reason: "Argument 'query' must be a string."
                )
            )
        }

        let query = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard query.isEmpty == false else {
            throw ExecutionError.appError(
                invalidInput(
                    toolCallID: toolCallID,
                    reason: "Argument 'query' must not be empty."
                )
            )
        }

        var category: String?
        if let categoryValue = object["category"] {
            guard case let .string(rawCategory) = categoryValue else {
                throw ExecutionError.appError(
                    invalidInput(
                        toolCallID: toolCallID,
                        reason: "Argument 'category' must be a string when provided."
                    )
                )
            }

            let normalizedCategory = rawCategory.trimmingCharacters(in: .whitespacesAndNewlines)
            guard normalizedCategory.isEmpty == false else {
                throw ExecutionError.appError(
                    invalidInput(
                        toolCallID: toolCallID,
                        reason: "Argument 'category' must not be empty when provided."
                    )
                )
            }
            category = normalizedCategory
        }

        return Arguments(query: query, category: category)
    }

    private static func makeStructuredStubOutput(
        query: String,
        category: String?
    ) -> JSONValue {
        var place: [String: JSONValue] = [
            "name": .string("Central Park"),
            "address": .string("New York, NY"),
            "distance_meters": .number(180)
        ]
        if let category {
            place["category"] = .string(category)
        }

        return .object([
            "status": .string("ok"),
            "query": .string(query),
            "places": .array([.object(place)])
        ])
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
}
