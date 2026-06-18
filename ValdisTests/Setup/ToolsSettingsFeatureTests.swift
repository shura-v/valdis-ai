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

    func testWebSearchTestUsesDraftBraveAPIKeyWithoutSavingSecret() async {
        let recordedRequest = LockIsolated<WebSearchRequest?>(nil)
        let store = TestStore(initialState: ToolsSettingsFeature.State()) {
            ToolsSettingsFeature()
        } withDependencies: {
            $0.webSearchClient = WebSearchClient(
                search: { request in
                    recordedRequest.setValue(request)
                    return [
                        WebSearchResult(
                            title: "Valdis",
                            url: "https://example.com",
                            snippet: "Result",
                            source: nil,
                            date: nil
                        )
                    ]
                }
            )
        }

        await store.send(.setWebSearchBraveAPIKey(" draft-token ")) {
            $0.webSearchBraveAPIKey = " draft-token "
        }

        await store.send(.testWebSearch) {
            $0.webSearchTestStatus = .running
        }

        await store.receive(.webSearchTestResponse(.success(1))) {
            $0.webSearchTestStatus = .success(resultCount: 1)
        }

        let request = recordedRequest.value
        XCTAssertEqual(request?.query, "Valdis")
        XCTAssertEqual(request?.resultLimit, 1)
        XCTAssertEqual(request?.settingsOverride, WebSearchSettings(providerKind: .brave))
        XCTAssertEqual(
            request?.secretOverrides[WebSearchKeychainRef.apiKey(for: .brave)],
            "draft-token"
        )
    }

    func testWebSearchTestAllowsSearXNGNoneAuthWithBaseURLOnly() async {
        let recordedRequest = LockIsolated<WebSearchRequest?>(nil)
        let store = TestStore(initialState: ToolsSettingsFeature.State()) {
            ToolsSettingsFeature()
        } withDependencies: {
            $0.defaults = .testValue
            $0.webSearchClient = WebSearchClient(
                search: { request in
                    recordedRequest.setValue(request)
                    return []
                }
            )
        }

        await store.send(.setWebSearchProviderKind(.searxng)) {
            $0.webSearchProviderKind = .searxng
        }
        await store.send(.setWebSearchSearXNGBaseURL("https://search.example.com")) {
            $0.webSearchSearXNGBaseURL = "https://search.example.com"
        }

        await store.send(.testWebSearch) {
            $0.webSearchTestStatus = .running
        }

        await store.receive(.webSearchTestResponse(.success(0))) {
            $0.webSearchTestStatus = .success(resultCount: 0)
        }

        XCTAssertEqual(recordedRequest.value?.query, "Valdis")
        XCTAssertEqual(
            recordedRequest.value?.settingsOverride,
            WebSearchSettings(
                providerKind: .searxng,
                searxngBaseURL: "https://search.example.com",
                searxngAuthMode: .none
            )
        )
        XCTAssertEqual(recordedRequest.value?.secretOverrides, [:])
    }

    func testWebSearchTestRequiresSearXNGBearerTokenForBearerAuth() async {
        let didCallSearch = LockIsolated(false)
        let store = TestStore(initialState: ToolsSettingsFeature.State()) {
            ToolsSettingsFeature()
        } withDependencies: {
            $0.defaults = .testValue
            $0.webSearchClient = WebSearchClient(
                search: { _ in
                    didCallSearch.setValue(true)
                    return []
                }
            )
        }

        await store.send(.setWebSearchProviderKind(.searxng)) {
            $0.webSearchProviderKind = .searxng
        }
        await store.send(.setWebSearchSearXNGBaseURL("https://search.example.com")) {
            $0.webSearchSearXNGBaseURL = "https://search.example.com"
        }
        await store.send(.setWebSearchSearXNGAuthMode(.bearer)) {
            $0.webSearchSearXNGAuthMode = .bearer
        }

        await store.send(.testWebSearch)

        XCTAssertFalse(didCallSearch.value)
    }

    func testWebSearchTestCancelsInFlightRequestWhenConfigurationChanges() async {
        let didCancel = LockIsolated(false)
        let store = TestStore(initialState: ToolsSettingsFeature.State()) {
            ToolsSettingsFeature()
        } withDependencies: {
            $0.webSearchClient = WebSearchClient(
                search: { _ in
                    do {
                        try await Task.sleep(for: .seconds(30))
                    } catch is CancellationError {
                        didCancel.setValue(true)
                        throw CancellationError()
                    }
                    return []
                }
            )
        }

        await store.send(.setWebSearchBraveAPIKey("token")) {
            $0.webSearchBraveAPIKey = "token"
        }

        await store.send(.testWebSearch) {
            $0.webSearchTestStatus = .running
        }

        await store.send(.setWebSearchBraveAPIKey("new-token")) {
            $0.webSearchBraveAPIKey = "new-token"
            $0.webSearchTestStatus = .idle
        }

        await store.finish()
        await Task.yield()
        XCTAssertTrue(didCancel.value)
    }

    func testWebSearchSecretSaveAndClearInvalidateToolCatalog() async {
        let invalidationCount = LockIsolated(0)
        let store = TestStore(initialState: ToolsSettingsFeature.State()) {
            ToolsSettingsFeature()
        } withDependencies: {
            $0.clientToolCatalogInvalidation = ClientToolCatalogInvalidationClient(
                invalidate: {
                    invalidationCount.withValue { $0 += 1 }
                },
                observe: {
                    AsyncStream { continuation in
                        continuation.finish()
                    }
                }
            )
        }

        await store.send(.webSearchSecretOperationResponse(.saveBraveAPIKey, .success(true))) {
            $0.hasStoredBraveAPIKey = true
            $0.webSearchBraveAPIKey = ""
        }
        await store.send(.webSearchSecretOperationResponse(.clearBraveAPIKey, .success(false))) {
            $0.hasStoredBraveAPIKey = false
            $0.webSearchBraveAPIKey = ""
        }

        await store.finish()

        XCTAssertEqual(invalidationCount.value, 2)
    }
}
