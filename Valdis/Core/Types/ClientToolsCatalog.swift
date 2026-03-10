import Foundation

enum ToolDefinitionCatalog {
    struct Tool: Equatable, Sendable {
        let id: String
        let name: String
        let displayName: String

        var dto: ToolDefinitionDTO {
            ToolDefinitionDTO(id: id, name: name, display_name: displayName)
        }
    }

    static let location = Tool(
        id: "location",
        name: "location",
        displayName: "Location"
    )

    static let supportedTools: [Tool] = [
        location
    ]

    static func snapshot(enabledToolIDs: [String]) -> [ToolDefinitionDTO] {
        let enabledIDs = Set(enabledToolIDs)
        return supportedTools
            .filter { enabledIDs.contains($0.id) }
            .map(\.dto)
    }
}
