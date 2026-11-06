import Foundation

/// Keeps the MCP catalog's runtime in step with the `.llm` provider: a server-backed
/// provider means the server owns MCP sources, any other provider runs them locally.
enum MCPRuntimeSelectionDriver {
    /// Runs until the `.llm` state stream ends or the calling task is cancelled.
    static func run(
        capabilitySessions: CapabilitySessionsClient,
        toolCatalog: MCPToolCatalogClient
    ) async {
        for await state in capabilitySessions.observe(.llm) {
            let selection: MCPRuntimeSelection = state.provider?.kind == .serverBacked
                ? .server
                : .local
            await toolCatalog.setRuntimeSelection(selection)
        }
    }
}
