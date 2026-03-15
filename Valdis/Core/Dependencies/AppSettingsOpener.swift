import Dependencies
import Foundation

struct AppSettingsOpener: Sendable {
    var open: @Sendable () async -> Void
}

extension AppSettingsOpener {
    static let live = AppSettingsOpener {
        await SystemSettingsOpener.openMicrophonePrivacySettings()
    }

    static let noop = AppSettingsOpener {}
}

private enum AppSettingsOpenerKey: DependencyKey {
    static let liveValue = AppSettingsOpener.live
    static let testValue = AppSettingsOpener.noop
    static let previewValue = AppSettingsOpener.live
}

extension DependencyValues {
    var appSettingsOpener: AppSettingsOpener {
        get { self[AppSettingsOpenerKey.self] }
        set { self[AppSettingsOpenerKey.self] = newValue }
    }
}
