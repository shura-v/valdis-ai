import ComposableArchitecture
import Foundation
import XCTest

@testable import Valdis

@MainActor
final class ToolsSettingsFeatureTests: XCTestCase {
    func testTaskPublishesMCPCatalogSnapshots() async {
        let snapshot = MCPToolCatalogSnapshot(
            configFileURL: URL(fileURLWithPath: "/tmp/mcp.json"),
            configError: nil,
            rows: [
                makeMCPRow(makeMCPDescriptor(serverName: "docs"), state: .notAuthorized)
            ]
        )
        let store = TestStore(initialState: ToolsSettingsFeature.State()) {
            ToolsSettingsFeature()
        } withDependencies: {
            $0.defaults = .testValue
            $0.secretsClient = SecretsClient(hasSecret: { _ in false })
            $0.locationAuthorization = LocationAuthorizationClient(
                current: { .denied },
                observe: { AsyncStream { $0.finish() } },
                requestAuthorization: {}
            )
            $0.mcpToolCatalogClient = .test(
                rows: {
                    AsyncStream { continuation in
                        continuation.yield(snapshot)
                        continuation.finish()
                    }
                }
            )
        }
        store.exhaustivity = .off

        await store.send(.task)
        await store.receive(\.mcpCatalogChanged) {
            $0.mcpCatalog = snapshot
        }
    }

    func testMCPCommandsForwardToCatalog() async {
        let commands = LockedValue<[String]>([])
        let store = TestStore(initialState: ToolsSettingsFeature.State()) {
            ToolsSettingsFeature()
        } withDependencies: {
            $0.mcpToolCatalogClient = .test(
                reload: { commands.withValue { $0.append("reload") } },
                setEnabled: { name, isEnabled in
                    commands.withValue { $0.append("setEnabled \(name) \(isEnabled)") }
                },
                signIn: { name in commands.withValue { $0.append("signIn \(name)") } },
                signOut: { name in commands.withValue { $0.append("signOut \(name)") } }
            )
        }

        await store.send(.reloadMCPConfig)
        await store.finish()
        await store.send(.setMCPToolSourceEnabled(serverName: "docs", isEnabled: false))
        await store.finish()
        await store.send(.signInMCPToolSource(serverName: "docs"))
        await store.finish()
        await store.send(.signOutMCPToolSource(serverName: "docs"))
        await store.finish()

        XCTAssertEqual(
            commands.get(),
            ["reload", "setEnabled docs false", "signIn docs", "signOut docs"]
        )
    }

    func testEditMCPConfigFailureShowsConfigError() async {
        let error = AppError(code: .mcp(.openFailed))
        let store = TestStore(initialState: ToolsSettingsFeature.State()) {
            ToolsSettingsFeature()
        } withDependencies: {
            $0.mcpConfigFileClient.openInDefaultEditor = { throw error }
        }

        await store.send(.editMCPConfig)
        await store.receive(.editMCPConfigFailed(error)) {
            $0.mcpCatalog.configError = error
        }
    }

    func testAppSettingsSnapshotLoadsIndividualToolSettings() async {
        let store = TestStore(initialState: ToolsSettingsFeature.State()) {
            ToolsSettingsFeature()
        }
        let snapshot = ToolsSettingsFeature.AppSettingsSnapshot(
            enabledLocalTools: [ClientToolRegistry.currentDateTime.id],
            useServerTools: true,
            webSearchEnabled: true
        )

        await store.send(.appSettingsChanged(snapshot)) {
            $0.enabledLocalToolIDs = [ClientToolRegistry.currentDateTime.id]
            $0.useServerTools = true
            $0.webSearchEnabled = true
            $0.hasLoadedSettings = true
        }
    }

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

        await store.send(.setWebSearchProviderKind(.brave)) {
            $0.webSearchProviderKind = .brave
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

        await store.send(.setWebSearchProviderKind(.brave)) {
            $0.webSearchProviderKind = .brave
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

    func testWebSearchProviderAndSearXNGSettingsPersistToDefaults() async {
        let persistedStrings = LockIsolated<[(key: String, value: String?)]>([])
        let store = TestStore(initialState: ToolsSettingsFeature.State()) {
            ToolsSettingsFeature()
        } withDependencies: {
            var defaults = DefaultsClient.testValue
            defaults.setString = { value, key in
                persistedStrings.withValue { writes in
                    writes.append((key: key.rawValue, value: value))
                }
            }
            $0.defaults = defaults
        }

        await store.send(.setWebSearchProviderKind(.brave)) {
            $0.webSearchProviderKind = .brave
        }
        await store.send(.setWebSearchProviderKind(.searxng)) {
            $0.webSearchProviderKind = .searxng
        }
        await store.send(.setWebSearchSearXNGBaseURL("  https://search.example.com/ui  ")) {
            $0.webSearchSearXNGBaseURL = "  https://search.example.com/ui  "
        }
        await store.send(.setWebSearchSearXNGAuthMode(.bearer)) {
            $0.webSearchSearXNGAuthMode = .bearer
        }
        await store.send(.setWebSearchSearXNGBaseURL("   ")) {
            $0.webSearchSearXNGBaseURL = "   "
        }

        await store.finish()

        XCTAssertEqual(
            persistedStrings.value.map { "\($0.key)=\($0.value ?? "nil")" },
            [
                "\(DefaultsKey<String>.webSearchProviderKind.rawValue)=\(WebSearchProviderKind.brave.rawValue)",
                "\(DefaultsKey<String>.webSearchProviderKind.rawValue)=\(WebSearchProviderKind.searxng.rawValue)",
                "\(DefaultsKey<String>.webSearchSearXNGBaseURL.rawValue)=https://search.example.com/ui",
                "\(DefaultsKey<String>.webSearchSearXNGAuthMode.rawValue)=\(SearXNGAuthMode.bearer.rawValue)",
                "\(DefaultsKey<String>.webSearchSearXNGBaseURL.rawValue)=nil"
            ]
        )
    }

    func testWebSearchSecretSetDeleteAndHasSecretFlowsUseSecretsClient() async {
        let braveRef = WebSearchKeychainRef.apiKey(for: .brave)
        let bearerRef = WebSearchKeychainRef.searxngBearerToken
        let storedRefs = LockIsolated<Set<String>>([braveRef, bearerRef])
        let setCalls = LockIsolated<[(secret: String, ref: String)]>([])
        let deleteCalls = LockIsolated<[String]>([])

        let store = TestStore(initialState: ToolsSettingsFeature.State()) {
            ToolsSettingsFeature()
        } withDependencies: {
            $0.defaults = .testValue
            $0.secretsClient = SecretsClient(
                hasSecret: { ref in
                    storedRefs.value.contains(ref)
                },
                setSecret: { secret, ref in
                    setCalls.withValue { $0.append((secret: secret, ref: ref)) }
                    _ = storedRefs.withValue { $0.insert(ref) }
                },
                deleteSecret: { ref in
                    deleteCalls.withValue { $0.append(ref) }
                    _ = storedRefs.withValue { $0.remove(ref) }
                }
            )
        }

        await store.send(.loadWebSearchSettings)
        await store.receive(.webSearchSettingsLoaded(
            ToolsSettingsFeature.WebSearchSettingsPayload(
                providerKind: .searxng,
                searxngBaseURL: "",
                searxngAuthMode: .none,
                hasStoredBraveAPIKey: true,
                hasStoredSearXNGBearerToken: true
            )
        )) {
            $0.webSearchProviderKind = .searxng
            $0.webSearchSearXNGBaseURL = ""
            $0.webSearchSearXNGAuthMode = .none
            $0.hasStoredBraveAPIKey = true
            $0.hasStoredSearXNGBearerToken = true
            $0.webSearchSecretError = nil
            $0.webSearchTestStatus = .idle
        }

        await store.send(.setWebSearchBraveAPIKey(" brave-token ")) {
            $0.webSearchBraveAPIKey = " brave-token "
        }
        await store.send(.saveWebSearchBraveAPIKey)
        await store.receive(.webSearchSecretOperationResponse(.saveBraveAPIKey, .success(true))) {
            $0.hasStoredBraveAPIKey = true
            $0.webSearchBraveAPIKey = ""
        }

        await store.send(.clearWebSearchBraveAPIKey)
        await store.receive(.webSearchSecretOperationResponse(.clearBraveAPIKey, .success(false))) {
            $0.hasStoredBraveAPIKey = false
            $0.webSearchBraveAPIKey = ""
        }

        await store.send(.setWebSearchSearXNGBearerToken(" bearer-token ")) {
            $0.webSearchSearXNGBearerToken = " bearer-token "
        }
        await store.send(.saveWebSearchSearXNGBearerToken)
        await store.receive(.webSearchSecretOperationResponse(.saveSearXNGBearerToken, .success(true))) {
            $0.hasStoredSearXNGBearerToken = true
            $0.webSearchSearXNGBearerToken = ""
        }

        await store.send(.clearWebSearchSearXNGBearerToken)
        await store.receive(.webSearchSecretOperationResponse(.clearSearXNGBearerToken, .success(false))) {
            $0.hasStoredSearXNGBearerToken = false
            $0.webSearchSearXNGBearerToken = ""
        }

        await store.finish()

        XCTAssertEqual(
            setCalls.value.map { "\($0.ref)=\($0.secret)" },
            [
                "\(braveRef)=brave-token",
                "\(bearerRef)=bearer-token"
            ]
        )
        XCTAssertEqual(deleteCalls.value, [braveRef, bearerRef])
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

private func makeMCPRow(
    _ descriptor: MCPToolSourceDescriptor,
    state: MCPToolSourceRowState
) -> MCPToolSourceRow {
    var row = MCPToolSourceRow(inspecting: descriptor, inspectionID: UUID())
    row.state = state
    return row
}
