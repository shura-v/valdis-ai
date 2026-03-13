import Foundation

enum ToolDefinitionCatalog {
    struct Tool: Equatable, Sendable {
        let id: String
        let name: String
        let displayName: String
        let description: String
        let inputSchema: JSONValue

        func definition(enabled: Bool) -> ToolDefinitionDTO {
            ToolDefinitionDTO(
                id: id,
                name: name,
                display_name: displayName,
                description: description,
                input_schema: inputSchema,
                enabled: enabled
            )
        }
    }

    static let location = Tool(
        id: "location",
        name: "location",
        displayName: "Location",
        description: "Returns the user's current location for location-aware requests.",
        inputSchema: .object([
            "type": .string("object"),
            "properties": .object([:]),
            "additionalProperties": .bool(false)
        ])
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
        ])
    )

    static let supportedTools: [Tool] = [
        location,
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
        case location.id:
            return locationAuthorizationStatus.allowsLocationToolExecution
        default:
            return true
        }
    }
}
