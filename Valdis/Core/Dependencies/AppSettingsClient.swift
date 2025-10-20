import ComposableArchitecture
import XCTestDynamicOverlay

struct AppSettingsClient: Sendable {
    var setFirstLaunch: @Sendable (Bool) async -> Void
    var setInitialSetupComplete: @Sendable (Bool) async -> Void
}

extension AppSettingsClient {
    static let unimplemented = Self(
        setFirstLaunch: { _ in XCTFail("AppSettingsClient.setFirstLaunch is unimplemented") },
        setInitialSetupComplete: { _ in XCTFail("AppSettingsClient.setInitialSetupComplete is unimplemented") }
    )

    static func live(settings: AppSettings) -> Self {
        Self(
            setFirstLaunch: { value in
                await MainActor.run {
                    settings.isFirstLaunch = value
                }
            },
            setInitialSetupComplete: { value in
                await MainActor.run {
                    settings.isInitialSetupComplete = value
                }
            }
        )
    }
}

extension AppSettingsDependency {
    static func live(settings: AppSettings) -> Self {
        Self(instance: { @MainActor in settings })
    }
}

struct AppSettingsDependency: Sendable {
    private let instance: @Sendable @MainActor () -> AppSettings

    init(instance: @escaping @Sendable @MainActor () -> AppSettings) {
        self.instance = instance
    }

    @MainActor
    func callAsFunction() -> AppSettings {
        instance()
    }
}

extension AppSettingsDependency: DependencyKey {
    static let liveValue = AppSettingsDependency(instance: { @MainActor in AppSettings.shared })
}

extension AppSettingsDependency: TestDependencyKey {
    static let previewValue = AppSettingsDependency(instance: { @MainActor in AppSettings.shared })
    static let testValue = AppSettingsDependency(instance: { @MainActor in
        XCTUnimplemented(
            "AppSettingsDependency.testValue",
            placeholder: AppSettings(defaults: UserDefaultsService(suiteName: "AppSettingsDependencyTests"))
        )
    })
}

extension AppSettingsDependency {
    static let unimplemented = AppSettingsDependency(instance: { @MainActor in
        XCTUnimplemented(
            "AppSettingsDependency.unimplemented",
            placeholder: AppSettings(defaults: UserDefaultsService(suiteName: "AppSettingsDependencyUnimplemented"))
        )
    })
}

private enum AppSettingsClientKey: DependencyKey {
    static let liveValue = AppSettingsClient.unimplemented
}

extension AppSettingsClientKey: TestDependencyKey {
    static let previewValue = AppSettingsClient.unimplemented
    static let testValue = AppSettingsClient.unimplemented
}

extension DependencyValues {
    var appSettings: AppSettingsDependency {
        get { self[AppSettingsDependency.self] }
        set { self[AppSettingsDependency.self] = newValue }
    }

    var appSettingsClient: AppSettingsClient {
        get { self[AppSettingsClientKey.self] }
        set { self[AppSettingsClientKey.self] = newValue }
    }
}
