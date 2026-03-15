import Foundation

enum ClientToolDefinitionCatalog {
    static func definition(
        for tool: any ClientTool.Type,
        enabled: Bool
    ) -> ToolDefinitionDTO {
        tool.definition(enabled: enabled)
    }

    static func snapshot(
        enabledToolIDs: [String],
        availabilityContext: ToolAvailabilityContext
    ) -> [ToolDefinitionDTO] {
        let enabledIDs = Set(enabledToolIDs)
        return ClientToolRegistry.all.map { tool in
            let isEnabled = enabledIDs.contains(tool.id)
                && tool.isAvailable(in: availabilityContext)
            return definition(
                for: tool,
                enabled: isEnabled
            )
        }
    }
}
