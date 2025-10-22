import Foundation
import ComposableArchitecture
import XCTestDynamicOverlay

struct AppSettingsClient: Sendable {
    var setFirstLaunch: @Sendable (Bool) async -> Void
    var setInitialSetupComplete: @Sendable (Bool) async -> Void
    var setLocalRealtimeServerEnabled: @Sendable (Bool) async -> Void
    var setRealtimeLocalServerPort: @Sendable (Int) async -> Void
    var setActiveConversationId: @Sendable (UUID?) async -> Void
}

extension AppSettingsClient {
    static let unimplemented = Self(
        setFirstLaunch: { _ in XCTFail("AppSettingsClient.setFirstLaunch is unimplemented") },
        setInitialSetupComplete: { _ in XCTFail("AppSettingsClient.setInitialSetupComplete is unimplemented") },
        setLocalRealtimeServerEnabled: { _ in XCTFail("AppSettingsClient.setLocalRealtimeServerEnabled is unimplemented") },
        setRealtimeLocalServerPort: { _ in XCTFail("AppSettingsClient.setRealtimeLocalServerPort is unimplemented") },
        setActiveConversationId: { _ in XCTFail("AppSettingsClient.setActiveConversationId is unimplemented") }
    )

    static func live(store: StoreOf<AppSettingsFeature>) -> Self {
        Self(
            setFirstLaunch: { value in
                await store.send(.setFirstLaunch(value))
            },
            setInitialSetupComplete: { value in
                await store.send(.setInitialSetupComplete(value))
            },
            setLocalRealtimeServerEnabled: { value in
                await store.send(.setLocalRealtimeServerEnabled(value))
            },
            setRealtimeLocalServerPort: { port in
                await store.send(.setRealtimeLocalServerPort(port))
            },
            setActiveConversationId: { id in
                await store.send(.setActiveConversationId(id))
            }
        )
    }
}

struct AppSettingsDependency: Sendable {
    private let resolve: @Sendable @MainActor () -> StoreOf<AppSettingsFeature>

    init(resolve: @escaping @Sendable @MainActor () -> StoreOf<AppSettingsFeature>) {
        self.resolve = resolve
    }

    @MainActor
    func callAsFunction() -> StoreOf<AppSettingsFeature> {
        resolve()
    }
}

extension AppSettingsDependency {
    static func live(store: StoreOf<AppSettingsFeature>) -> Self {
        Self(resolve: { @MainActor in store })
    }
}

extension AppSettingsDependency: DependencyKey {
    static let liveValue = AppSettingsDependency.unimplemented
}

extension AppSettingsDependency: TestDependencyKey {
    static let previewValue = AppSettingsDependency.unimplemented
    static let testValue = AppSettingsDependency.unimplemented
}

extension AppSettingsDependency {
    static let unimplemented = AppSettingsDependency(resolve: {
        @MainActor in
        XCTFail("AppSettingsDependency.unimplemented is not configured")
        return Store(initialState: .init()) { AppSettingsFeature() }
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
