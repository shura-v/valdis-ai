import Dependencies
import Foundation

enum SystemSettingsDestination: Sendable, Equatable {
    case app
    case microphonePrivacy
    case locationPrivacy
    case appleIntelligence
    case spokenContent
}

struct SystemSettingsClient: Sendable {
    var open: @Sendable (SystemSettingsDestination) async -> Void
}

extension SystemSettingsClient {
    static let live = SystemSettingsClient { destination in
        await SystemSettingsOpener.open(destination)
    }

    static let noop = SystemSettingsClient { _ in }
}

private enum SystemSettingsClientKey: DependencyKey {
    static let liveValue = SystemSettingsClient.live
    static let testValue = SystemSettingsClient.noop
    static let previewValue = SystemSettingsClient.live
}

extension DependencyValues {
    var systemSettingsClient: SystemSettingsClient {
        get { self[SystemSettingsClientKey.self] }
        set { self[SystemSettingsClientKey.self] = newValue }
    }
}
