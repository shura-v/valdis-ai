import Foundation

enum ClientToolDefinitionCatalog {
    static func definition(
        for tool: any ClientTool.Type,
        enabled: Bool,
        systemInstructionContext: ToolSystemInstructionContext
    ) -> ToolDefinitionDTO {
        tool.definition(
            enabled: enabled,
            systemInstructionContext: systemInstructionContext
        )
    }

    static func snapshot(
        enabledLocalToolIDs: [String],
        webSearchEnabled: Bool,
        availabilityContext: ToolAvailabilityContext,
        systemInstructionContext: ToolSystemInstructionContext
    ) -> [ToolDefinitionDTO] {
        let enabledIDs = Set(enabledLocalToolIDs)
        return ClientToolRegistry.all.map { tool in
            let hasUserIntent: Bool
            if tool.id == WebSearchTool.id {
                hasUserIntent = webSearchEnabled
            } else {
                hasUserIntent = enabledIDs.contains(tool.id)
            }
            let isEnabled = hasUserIntent && tool.isAvailable(in: availabilityContext)
            return definition(
                for: tool,
                enabled: isEnabled,
                systemInstructionContext: systemInstructionContext
            )
        }
    }
}
