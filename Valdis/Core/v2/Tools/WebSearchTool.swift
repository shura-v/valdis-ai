import Foundation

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
        .failure(
            AppError(
                code: .inference(.toolExecutionUnavailable),
                context: nil,
                details: AppErrorDetails([
                    "tool_call_id": request.toolCallID.uuidString,
                    "tool_name": request.toolName
                ]),
                underlying: nil
            )
        )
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
        request _: ToolExecutionRequest,
        appError: AppError
    ) -> ToolExecutionOutcome {
        .failure(appError)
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
