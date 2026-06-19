import Foundation

enum ClientToolRegistry {
    static var nearbyPlaces: any ClientTool.Type { NearbyPlacesTool.self }
    static var currentDateTime: any ClientTool.Type { CurrentDateTimeTool.self }
    static var webSearch: any ClientTool.Type { WebSearchTool.self }

    static var all: [any ClientTool.Type] {
        [
            nearbyPlaces,
            currentDateTime,
            webSearch
        ]
    }

    static var allNames: [String] {
        [
            NearbyPlacesTool.name,
            CurrentDateTimeTool.name,
            WebSearchTool.name
        ]
    }

    static func tool(named name: String) -> (any ClientTool.Type)? {
        all.first { $0.name == name }
    }
}
