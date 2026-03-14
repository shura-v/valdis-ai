import Foundation

enum ToolDefinitionCatalog {
    struct Tool: Equatable, Sendable {
        let id: String
        let name: String
        let displayName: String
        let description: String
        let inputSchema: JSONValue
        let executionPolicy: ToolExecutionPolicyDTO
        let systemInstruction: String?

        func definition(enabled: Bool) -> ToolDefinitionDTO {
            ToolDefinitionDTO(
                id: id,
                name: name,
                display_name: displayName,
                description: description,
                input_schema: inputSchema,
                enabled: enabled,
                execution_policy: executionPolicy,
                system_instruction: systemInstruction
            )
        }
    }

    static let nearbyPlaces = Tool(
        id: "nearby_places",
        name: "nearby_places",
        displayName: "Nearby Places",
        description: "Finds nearby places using the user's current location.",
        inputSchema: .object([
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
        ]),
        executionPolicy: ToolExecutionPolicyDTO(
            timeout_seconds: 15
        ),
        systemInstruction: """
        For nearby place results, answer in the configured language, keep place names recognizable, adapt address wording when helpful, and do not invent details not present in the tool result.
        """
    )

    static let currentDateTime = Tool(
        id: "current_date_time",
        name: "current_date_time",
        displayName: "Date and Time",
        description: "Returns the current local date and time.",
        inputSchema: .object([
            "type": .string("object"),
            "properties": .object([:]),
            "additionalProperties": .bool(false)
        ]),
        executionPolicy: ToolExecutionPolicyDTO(
            timeout_seconds: 5
        ),
        systemInstruction: nil
    )

    static let supportedTools: [Tool] = [
        nearbyPlaces,
        currentDateTime
    ]

    static func snapshot(
        enabledToolIDs: [String],
        locationAuthorizationStatus: LocationAuthorizationStatus = .authorized
    ) -> [ToolDefinitionDTO] {
        let enabledIDs = Set(enabledToolIDs)
        return supportedTools
            .map { tool in
                let isEnabled = enabledIDs.contains(tool.id) && isToolAvailable(
                    toolID: tool.id,
                    locationAuthorizationStatus: locationAuthorizationStatus
                )
                return tool.definition(enabled: isEnabled)
            }
    }

    private static func isToolAvailable(
        toolID: String,
        locationAuthorizationStatus: LocationAuthorizationStatus
    ) -> Bool {
        switch toolID {
        case nearbyPlaces.id:
            return locationAuthorizationStatus.allowsLocationToolExecution
        default:
            return true
        }
    }
}
