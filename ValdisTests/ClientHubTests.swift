import XCTest
@testable import Valdis

final class ClientHubTests: XCTestCase {
    func testMergeToolCatalogPrefersEnabledClientToolByName() {
        let catalog = ClientHub.mergeToolCatalog(
            clientToolsEnabled: true,
            clientTools: [makeTool(id: "client.nearby_places", name: NearbyPlacesTool.name, enabled: true)],
            includeServerLocalTools: true,
            serverLocalTools: [makeTool(id: "server.nearby_places", name: NearbyPlacesTool.name, enabled: true)]
        )

        XCTAssertEqual(catalog, [makeTool(id: "client.nearby_places", name: NearbyPlacesTool.name, enabled: true)])
    }

    func testMergeToolCatalogSuppressesServerToolWhenClientDisablesSameName() {
        let catalog = ClientHub.mergeToolCatalog(
            clientToolsEnabled: true,
            clientTools: [makeTool(id: "client.nearby_places", name: NearbyPlacesTool.name, enabled: false)],
            includeServerLocalTools: true,
            serverLocalTools: [
                makeTool(id: "server.nearby_places", name: NearbyPlacesTool.name, enabled: true),
                makeTool(id: "server.weather", name: "weather", enabled: true)
            ]
        )

        XCTAssertEqual(catalog, [makeTool(id: "server.weather", name: "weather", enabled: true)])
    }

    func testMergeToolCatalogIgnoresServerLocalToolsWhenUseServerToolsDisabled() {
        let catalog = ClientHub.mergeToolCatalog(
            clientToolsEnabled: true,
            clientTools: [makeTool(id: "client.nearby_places", name: NearbyPlacesTool.name, enabled: true)],
            includeServerLocalTools: false,
            serverLocalTools: [makeTool(id: "server.weather", name: "weather", enabled: true)]
        )

        XCTAssertEqual(catalog, [makeTool(id: "client.nearby_places", name: NearbyPlacesTool.name, enabled: true)])
    }

    func testMergeToolCatalogAppendsMcpToolsAfterClientAndServerTools() {
        let catalog = ClientHub.mergeToolCatalog(
            clientToolsEnabled: true,
            clientTools: [makeTool(id: "client.nearby_places", name: NearbyPlacesTool.name, enabled: true)],
            includeServerLocalTools: true,
            serverLocalTools: [
                makeTool(id: "server.weather", name: "weather", enabled: true)
            ],
            mcpTools: [
                makeTool(id: "mcp.weather", name: "weather", enabled: true),
                makeTool(id: "mcp.calendar", name: "calendar", enabled: true)
            ]
        )

        XCTAssertEqual(
            catalog,
            [
                makeTool(id: "client.nearby_places", name: NearbyPlacesTool.name, enabled: true),
                makeTool(id: "server.weather", name: "weather", enabled: true),
                makeTool(id: "mcp.calendar", name: "calendar", enabled: true)
            ]
        )
    }

    func testMergeToolCatalogReturnsEmptyWhenToolsDisabled() {
        let catalog = ClientHub.mergeToolCatalog(
            clientToolsEnabled: false,
            clientTools: [makeTool(id: "client.nearby_places", name: NearbyPlacesTool.name, enabled: true)],
            includeServerLocalTools: true,
            serverLocalTools: [makeTool(id: "server.weather", name: "weather", enabled: true)]
        )

        XCTAssertTrue(catalog.isEmpty)
    }
}

private func makeTool(id: String, name: String, enabled: Bool) -> ToolDefinitionDTO {
    ToolDefinitionDTO(
        id: id,
        name: name,
        display_name: name.capitalized,
        description: "\(name) description",
        input_schema: .object([
            "type": .string("object"),
            "properties": .object([:]),
            "additionalProperties": .bool(false)
        ]),
        enabled: enabled
    )
}
