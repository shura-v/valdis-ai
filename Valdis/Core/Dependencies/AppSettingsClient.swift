import Foundation
import ComposableArchitecture
import XCTestDynamicOverlay

struct AppSettingsClient: Sendable {
    var setFirstLaunch: @Sendable (Bool) async -> Void
    var setInitialSetupComplete: @Sendable (Bool) async -> Void
    var setLocalRealtimeServerEnabled: @Sendable (Bool) async -> Void
    var setAvatarActive: @Sendable (Bool) async -> Void
    var setRealtimeLocalServerPort: @Sendable (Int) async -> Void
    var setActiveConversationId: @Sendable (UUID?) async -> Void
    var setLanguageCode: @Sendable (String) async -> Void
    var setGlobalSystemPrompt: @Sendable (String) async -> Void
    var setUseTools: @Sendable (Bool) async -> Void
    var setEnabledLocalTools: @Sendable ([String]) async -> Void
    var setUseServerTools: @Sendable (Bool) async -> Void
    var setWebSearchEnabled: @Sendable (Bool) async -> Void
}

extension AppSettingsClient {
    static let unimplemented = Self(
        setFirstLaunch: { _ in XCTFail("AppSettingsClient.setFirstLaunch is unimplemented") },
        setInitialSetupComplete: { _ in XCTFail("AppSettingsClient.setInitialSetupComplete is unimplemented") },
        setLocalRealtimeServerEnabled: { _ in XCTFail("AppSettingsClient.setLocalRealtimeServerEnabled is unimplemented") },
        setAvatarActive: { _ in XCTFail("AppSettingsClient.setAvatarActive is unimplemented") },
        setRealtimeLocalServerPort: { _ in XCTFail("AppSettingsClient.setRealtimeLocalServerPort is unimplemented") },
        setActiveConversationId: { _ in XCTFail("AppSettingsClient.setActiveConversationId is unimplemented") },
        setLanguageCode: { _ in XCTFail("AppSettingsClient.setLanguageCode is unimplemented") },
        setGlobalSystemPrompt: { _ in XCTFail("AppSettingsClient.setGlobalSystemPrompt is unimplemented") },
        setUseTools: { _ in XCTFail("AppSettingsClient.setUseTools is unimplemented") },
        setEnabledLocalTools: { _ in XCTFail("AppSettingsClient.setEnabledLocalTools is unimplemented") },
        setUseServerTools: { _ in XCTFail("AppSettingsClient.setUseServerTools is unimplemented") },
        setWebSearchEnabled: { _ in XCTFail("AppSettingsClient.setWebSearchEnabled is unimplemented") }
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
            setAvatarActive: { value in
                await store.send(.setAvatarActive(value))
            },
            setRealtimeLocalServerPort: { port in
                await store.send(.setRealtimeLocalServerPort(port))
            },
            setActiveConversationId: { id in
                await store.send(.setActiveConversationId(id))
            },
            setLanguageCode: { code in
                await store.send(.setLanguageCode(code))
            },
            setGlobalSystemPrompt: { prompt in
                await store.send(.setGlobalSystemPrompt(prompt))
            },
            setUseTools: { value in
                await store.send(.setUseTools(value))
            },
            setEnabledLocalTools: { ids in
                await store.send(.setEnabledLocalTools(ids))
            },
            setUseServerTools: { value in
                await store.send(.setUseServerTools(value))
            },
            setWebSearchEnabled: { value in
                await store.send(.setWebSearchEnabled(value))
            }
        )
    }

    static let testValue = Self(
        setFirstLaunch: { _ in },
        setInitialSetupComplete: { _ in },
        setLocalRealtimeServerEnabled: { _ in },
        setAvatarActive: { _ in },
        setRealtimeLocalServerPort: { _ in },
        setActiveConversationId: { _ in },
        setLanguageCode: { _ in },
        setGlobalSystemPrompt: { _ in },
        setUseTools: { _ in },
        setEnabledLocalTools: { _ in },
        setUseServerTools: { _ in },
        setWebSearchEnabled: { _ in }
    )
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
    static let previewValue = AppSettingsDependency.testStore
    static let testValue = AppSettingsDependency.testStore
}

extension AppSettingsDependency {
    static let unimplemented = AppSettingsDependency(resolve: {
        @MainActor in
        XCTFail("AppSettingsDependency.unimplemented is not configured")
        return Store(initialState: .init()) { AppSettingsFeature() }
    })

    static let testStore = AppSettingsDependency(resolve: {
        @MainActor in Store(initialState: .init()) { AppSettingsFeature() }
    })
}

private enum AppSettingsClientKey: DependencyKey {
    static let liveValue = AppSettingsClient.unimplemented
}

extension AppSettingsClientKey: TestDependencyKey {
    static let previewValue = AppSettingsClient.testValue
    static let testValue = AppSettingsClient.testValue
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
