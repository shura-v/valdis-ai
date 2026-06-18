import Foundation
import Dependencies

enum WebSearchTool: ClientTool {
    static let id = "web_search"
    static let name = "web_search"
    static let displayName = "Web Search"
    static let description = "Searches the web for current or external information and returns normalized search results."
    static let inputSchema: JSONValue = .object([
        "type": .string("object"),
        "properties": .object([
            "query": .object([
                "type": .string("string"),
                "description": .string("Search query to run on the configured web search provider.")
            ]),
            "result_limit": .object([
                "type": .string("number"),
                "description": .string("Optional maximum number of results to return. Defaults to 5.")
            ])
        ]),
        "required": .array([.string("query")]),
        "additionalProperties": .bool(false)
    ])
    static let executionPolicy = ToolExecutionPolicyDTO(timeout_seconds: 20)
    static let outputSchema: JSONValue = .object([
        "oneOf": .array([
            successOutputSchema(statusValues: [.string("ok"), .string("no_results")]),
            errorOutputSchema
        ])
    ])

    private struct Arguments {
        let query: String
        let resultLimit: Int
    }

    static func systemInstruction(context _: ToolSystemInstructionContext) -> String? {
        """
        Use web_search when the user asks for current facts, external web information, recent events, prices, schedules, product availability, or source-backed lookup. Do not use it for stable knowledge, local app state, private user data, or ordinary conversation. Write search queries in the language most likely to find authoritative results. After using web_search, answer from the returned results and do not invent details not present in them.
        """
    }

    static func isAvailable(
        in context: ToolAvailabilityContext
    ) -> Bool {
        switch context.webSearch.providerKind {
        case .brave:
            return context.webSearch.hasBraveAPIKey
        case .searxng:
            let hasBaseURL = context.webSearch.searxngBaseURL
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .isEmpty == false
            guard hasBaseURL else { return false }
            switch context.webSearch.searxngAuthMode {
            case .none:
                return true
            case .bearer:
                return context.webSearch.hasSearXNGBearerToken
            }
        }
    }

    static func execute(
        request: ToolExecutionRequest,
        context _: ToolExecutionContext
    ) async throws -> ToolExecutionOutcome {
        try await WebSearchExecutor().execute(request: request)
    }

    static func neutralResult(request: ToolExecutionRequest) -> ToolExecutionResult {
        ToolExecutionResult(
            toolCallID: request.toolCallID,
            toolName: request.toolName,
            output: .object([
                "status": .string("no_results"),
                "query": .string(""),
                "results": .array([])
            ])
        )
    }

    static func classifyFailure(
        request: ToolExecutionRequest,
        appError: AppError
    ) -> ToolExecutionOutcome {
        switch appError.code {
        case .inference(.invalidRequest),
             .inference(.toolExecutionInvalidInput),
             .inference(.toolExecutionFailed),
             .inference(.toolExecutionTimedOut),
             .inference(.toolExecutionRateLimited),
             .network(.unreachable),
             .network(.timedOut),
             .network(.internalServerError),
             .network(.connectionLost),
             .network(.tlsFailure),
             .auth(.unauthorized),
             .auth(.forbidden),
             .provider(.apiKeyMissing),
             .provider(.invalidBaseURL),
             .provider(.invalidResponse),
             .provider(.operationFailed),
             .provider(.credentialUnavailable):
            .recoverable(
                result: recoverableFailureResult(
                    request: request,
                    query: recoverableFailureQuery(
                        request: request,
                        appError: appError
                    ),
                    appError: appError
                ),
                appError: appError
            )
        default:
            .failure(appError)
        }
    }

    private struct WebSearchExecutor {
        @Dependency(\.webSearchClient) private var webSearchClient

        func execute(request: ToolExecutionRequest) async throws -> ToolExecutionOutcome {
            var validatedArguments: Arguments?
            do {
                let arguments = try WebSearchTool.validateArguments(
                    request.arguments,
                    request: request
                )
                validatedArguments = arguments
                let results = try await webSearchClient.search(
                    WebSearchRequest(
                        query: arguments.query,
                        resultLimit: arguments.resultLimit
                    )
                )
                return .success(
                    WebSearchTool.successResult(
                        request: request,
                        query: arguments.query,
                        results: results
                    )
                )
            } catch is CancellationError {
                throw CancellationError()
            } catch let appError as AppError {
                return WebSearchTool.classifyFailure(
                    request: request,
                    appError: WebSearchTool.decorate(
                        appError: appError,
                        request: request,
                        query: validatedArguments?.query
                    )
                )
            } catch {
                return WebSearchTool.classifyFailure(
                    request: request,
                    appError: WebSearchTool.decorate(
                        appError: AppError.from(error),
                        request: request,
                        query: validatedArguments?.query
                    )
                )
            }
        }
    }

    private static func validateArguments(
        _ arguments: JSONValue,
        request: ToolExecutionRequest
    ) throws -> Arguments {
        guard case let .object(object) = arguments else {
            throw invalidInput(
                request: request,
                reason: "Arguments must be a JSON object."
            )
        }

        let allowedKeys: Set<String> = ["query", "result_limit"]
        if let unexpectedKey = object.keys.first(where: { allowedKeys.contains($0) == false }) {
            throw invalidInput(
                request: request,
                reason: "Unexpected argument '\(unexpectedKey)'. Allowed arguments: query, result_limit."
            )
        }

        guard let queryValue = object["query"] else {
            throw invalidInput(
                request: request,
                reason: "Missing required argument 'query'."
            )
        }
        guard case let .string(rawQuery) = queryValue else {
            throw invalidInput(
                request: request,
                reason: "Argument 'query' must be a string."
            )
        }
        let query = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard query.isEmpty == false else {
            throw invalidInput(
                request: request,
                reason: "Argument 'query' must not be empty."
            )
        }

        var resultLimit = 5
        if let resultLimitValue = object["result_limit"] {
            guard case let .number(rawResultLimit) = resultLimitValue else {
                throw invalidInput(
                    request: request,
                    reason: "Argument 'result_limit' must be a number when provided."
                )
            }
            guard rawResultLimit.isFinite,
                  rawResultLimit.rounded(.towardZero) == rawResultLimit
            else {
                throw invalidInput(
                    request: request,
                    reason: "Argument 'result_limit' must be an integer when provided."
                )
            }
            guard rawResultLimit >= 1, rawResultLimit <= 10 else {
                throw invalidInput(
                    request: request,
                    reason: "Argument 'result_limit' must be between 1 and 10."
                )
            }
            resultLimit = Int(rawResultLimit)
        }

        return Arguments(
            query: query,
            resultLimit: resultLimit
        )
    }

    private static func successResult(
        request: ToolExecutionRequest,
        query: String,
        results: [WebSearchResult]
    ) -> ToolExecutionResult {
        ToolExecutionResult(
            toolCallID: request.toolCallID,
            toolName: request.toolName,
            output: .object([
                "status": .string(results.isEmpty ? "no_results" : "ok"),
                "query": .string(query),
                "results": .array(results.map { result in
                    var object: [String: JSONValue] = [
                        "title": .string(result.title),
                        "url": .string(result.url),
                        "snippet": .string(result.snippet)
                    ]
                    if let source = result.source {
                        object["source"] = .string(source)
                    }
                    if let date = result.date {
                        object["date"] = .string(date)
                    }
                    return .object(object)
                })
            ])
        )
    }

    private static func recoverableFailureResult(
        request: ToolExecutionRequest,
        query: String,
        appError: AppError
    ) -> ToolExecutionResult {
        ToolExecutionResult(
            toolCallID: request.toolCallID,
            toolName: request.toolName,
            output: .object([
                "status": .string("error"),
                "query": .string(query),
                "error": .object([
                    "code": .string(appError.code.stableCode),
                    "message": .string(appError.userFacingMessage)
                ])
            ])
        )
    }

    private static func recoverableFailureQuery(
        request: ToolExecutionRequest,
        appError: AppError
    ) -> String {
        if let query = appError.details?.entries["query"] {
            return query
        }

        guard case let .object(object) = request.arguments,
              case let .string(rawQuery)? = object["query"]
        else {
            return ""
        }

        let query = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        return query.isEmpty ? "" : query
    }

    private static func invalidInput(
        request: ToolExecutionRequest,
        reason: String
    ) -> AppError {
        AppError(
            code: .inference(.toolExecutionInvalidInput),
            context: nil,
            details: AppErrorDetails([
                "tool_call_id": request.toolCallID.uuidString,
                "tool_name": request.toolName,
                "reason": reason
            ]),
            underlying: nil
        )
    }

    private static func decorate(
        appError: AppError,
        request: ToolExecutionRequest,
        query: String?
    ) -> AppError {
        var details = appError.details?.entries ?? [:]
        details["tool_call_id"] = request.toolCallID.uuidString
        details["tool_name"] = request.toolName
        if let query {
            details["query"] = query
        }
        let code: AppErrorCode
        switch appError.code {
        case .inference(.rateLimited):
            details["upstream_app_error_code"] = appError.code.stableCode
            code = .inference(.toolExecutionRateLimited)
        default:
            code = appError.code
        }

        return AppError(
            code: code,
            context: appError.context,
            details: AppErrorDetails(details),
            underlying: appError.underlying
        )
    }

    private static func successOutputSchema(statusValues: [JSONValue]) -> JSONValue {
        .object([
            "type": .string("object"),
            "properties": .object([
                "status": .object([
                    "type": .string("string"),
                    "enum": .array(statusValues),
                    "description": .string("Web search result status.")
                ]),
                "query": .object([
                    "type": .string("string"),
                    "description": .string("Normalized query used for web search.")
                ]),
                "results": .object([
                    "type": .string("array"),
                    "items": .object([
                        "type": .string("object"),
                        "properties": .object([
                            "title": .object([
                                "type": .string("string"),
                                "description": .string("Search result title.")
                            ]),
                            "url": .object([
                                "type": .string("string"),
                                "description": .string("Canonical result URL.")
                            ]),
                            "snippet": .object([
                                "type": .string("string"),
                                "description": .string("Short result summary or description.")
                            ]),
                            "source": .object([
                                "type": .string("string"),
                                "description": .string("Optional source or site name when provided by the search provider.")
                            ]),
                            "date": .object([
                                "type": .string("string"),
                                "description": .string("Optional publication or indexed date when provided by the search provider.")
                            ])
                        ]),
                        "required": .array([
                            .string("title"),
                            .string("url"),
                            .string("snippet")
                        ]),
                        "additionalProperties": .bool(false)
                    ])
                ])
            ]),
            "required": .array([
                .string("status"),
                .string("query"),
                .string("results")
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
                "description": .string("Web search recoverable failure status.")
            ]),
            "query": .object([
                "type": .string("string"),
                "description": .string("Normalized query used for web search.")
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
            .string("query"),
            .string("error")
        ]),
        "additionalProperties": .bool(false)
    ])
}
