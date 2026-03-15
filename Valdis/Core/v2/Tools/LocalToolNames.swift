import Foundation

enum LocalToolNames {
    private static var namespace: String {
        AppEnvironment.shared.appName.lowercased()
    }

    static var currentDateTime: String {
        "\(namespace).current_date_time"
    }

    static var nearbyPlaces: String {
        "\(namespace).nearby_places"
    }
}
