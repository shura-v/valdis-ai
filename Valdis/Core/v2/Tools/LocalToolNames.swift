import Foundation

enum LocalToolNames {
    private static let namespace = "app"

    static var currentDateTime: String {
        "\(namespace)_current-date-time"
    }

    static var nearbyPlaces: String {
        "\(namespace)_nearby-places"
    }
}
