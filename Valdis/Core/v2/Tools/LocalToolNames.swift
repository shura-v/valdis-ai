import Foundation

enum LocalToolNames {
    private static let namespace = "app"

    static var currentDateTime: String {
        "\(namespace)_current_date_time"
    }

    static var nearbyPlaces: String {
        "\(namespace)_nearby_places"
    }

    static var webSearch: String {
        "\(namespace)_web_search"
    }
}
