import Foundation

enum ClientToolRegistry {
    static var nearbyPlaces: any ClientTool.Type { NearbyPlacesTool.self }
    static var currentDateTime: any ClientTool.Type { CurrentDateTimeTool.self }

    static var all: [any ClientTool.Type] {
        [
            nearbyPlaces,
            currentDateTime
        ]
    }

    static func tool(named name: String) -> (any ClientTool.Type)? {
        all.first { $0.name == name }
    }
}
