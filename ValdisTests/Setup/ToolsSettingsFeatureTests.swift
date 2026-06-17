import ComposableArchitecture
import XCTest

@testable import Valdis

@MainActor
final class ToolsSettingsFeatureTests: XCTestCase {
    func testEnablingLocationRequestsAuthorization() async {
        let didRequestAuthorization = LockIsolated(false)
        let store = TestStore(initialState: ToolsSettingsFeature.State()) {
            ToolsSettingsFeature()
        } withDependencies: {
            $0.appSettingsClient = .testValue
            $0.defaults = .testValue
            $0.secretsClient = SecretsClient(hasSecret: { _ in false })
            $0.locationAuthorization = LocationAuthorizationClient(
                current: { .denied },
                observe: {
                    AsyncStream { continuation in
                        continuation.yield(.denied)
                        continuation.finish()
                    }
                },
                requestAuthorization: {
                    didRequestAuthorization.setValue(true)
                }
            )
        }

        await store.send(.task)
        await store.receive(.loadWebSearchSettings)
        await store.receive(
            .webSearchSettingsLoaded(
                .init(
                    providerKind: .brave,
                    searxngBaseURL: "",
                    searxngAuthMode: .none,
                    hasStoredBraveAPIKey: false,
                    hasStoredSearXNGBearerToken: false
                )
            )
        )
        await store.receive(.reloadMCPConfig)
        await store.receive(.reloadMCPConfigResponse(.success(.init(fileURL: URL(fileURLWithPath: "/tmp/mcp.json"))))) {
            $0.mcpConfigFileURL = URL(fileURLWithPath: "/tmp/mcp.json")
            $0.mcpConfigError = nil
        }
        await store.receive(.locationAuthorizationStatusChanged(.denied))

        await store.send(.setLocalToolEnabled("nearby_places", true)) {
            $0.enabledLocalToolIDs = ["nearby_places"]
        }

        XCTAssertTrue(didRequestAuthorization.value)
    }

    func testDeniedLocationKeepsToggleEnabledAndShowsWarning() async {
        let store = TestStore(initialState: ToolsSettingsFeature.State()) {
            ToolsSettingsFeature()
        } withDependencies: {
            $0.appSettingsClient = .testValue
            $0.locationAuthorization = .testValue
        }

        await store.send(.setLocalToolEnabled("nearby_places", true)) {
            $0.enabledLocalToolIDs = ["nearby_places"]
        }

        XCTAssertEqual(
            store.state.locationPermissionWarning,
            "Location access is denied. Allow it in System Settings to use this tool."
        )
        XCTAssertTrue(store.state.enabledLocalToolIDs.contains("nearby_places"))
    }
}
