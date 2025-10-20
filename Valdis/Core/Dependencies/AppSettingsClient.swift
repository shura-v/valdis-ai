import Combine
import ComposableArchitecture
import XCTestDynamicOverlay

struct AppSettingsClient: Sendable {
    var observeRoute: @Sendable () -> AsyncStream<RootFeature.Route>
    var setFirstLaunch: @Sendable (Bool) async -> Void
    var setInitialSetupComplete: @Sendable (Bool) async -> Void
}

extension AppSettingsClient {
    static let unimplemented = Self(
        observeRoute: {
            AsyncStream { continuation in
                XCTFail("AppSettingsClient.observeRoute is unimplemented")
                continuation.finish()
            }
        },
        setFirstLaunch: { _ in XCTFail("AppSettingsClient.setFirstLaunch is unimplemented") },
        setInitialSetupComplete: { _ in XCTFail("AppSettingsClient.setInitialSetupComplete is unimplemented") }
    )

    static func live(settings: AppSettings) -> Self {
        Self(
            observeRoute: {
                AsyncStream { continuation in
                    continuation.yield(RootFeature.Route.resolve(from: settings))

                    let cancellable = Publishers.Merge(
                        settings.$isFirstLaunch.map { _ in () },
                        settings.$isInitialSetupComplete.map { _ in () }
                    )
                    .map { RootFeature.Route.resolve(from: settings) }
                    .sink { route in
                        continuation.yield(route)
                    }

                    continuation.onTermination = { _ in
                        cancellable.cancel()
                    }
                }
            },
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

private enum AppSettingsClientKey: DependencyKey {
    static let liveValue = AppSettingsClient.unimplemented
}

extension DependencyValues {
    var appSettings: AppSettingsClient {
        get { self[AppSettingsClientKey.self] }
        set { self[AppSettingsClientKey.self] = newValue }
    }
}
