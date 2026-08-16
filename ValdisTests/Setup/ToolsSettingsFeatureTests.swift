import ComposableArchitecture
import Foundation
import MCP
import XCTest

@testable import Valdis

@MainActor
final class ToolsSettingsFeatureTests: XCTestCase {
    func testMCPSourceInspectionsPublishProgressivelyAndIndependently() async {
        let fileURL = URL(fileURLWithPath: "/tmp/mcp.json")
        let failedError = AppError(code: .mcp(.processLaunchFailed))
        let readyDescriptor = makeMCPDescriptor(serverName: "ready")
        let stalledDescriptor = makeMCPDescriptor(serverName: "stalled")
        let snapshot = makeMCPConfigSnapshot(
            fileURL: fileURL,
            descriptors: [readyDescriptor, stalledDescriptor]
        )
        let readyInspectionID = testUUID(1)
        let stalledInspectionID = testUUID(2)
        let uuidValues = LockedValue([readyInspectionID, stalledInspectionID])
        let inspections = MCPInspectionController()
        let readyTool = makeMCPTool(name: "ready-tool")
        var initialState = ToolsSettingsFeature.State()
        initialState.hasResolvedMCPRuntimeSelection = true
        let store = TestStore(initialState: initialState) {
            ToolsSettingsFeature()
        } withDependencies: {
            $0.uuid = IdGenerator {
                uuidValues.withValue { $0.removeFirst() }
            }
            $0.mcpConfigFileClient = MCPConfigFileClient(
                reload: { snapshot },
                openInDefaultEditor: {}
            )
            $0.mcpToolSourceClient = .test(
                inspect: { descriptor in
                    try await inspections.inspect(descriptor)
                }
            )
        }

        await store.send(.reloadMCPConfig)

        await store.receive(.reloadMCPConfigResponse(.success(snapshot))) {
            $0.mcpConfigFileURL = fileURL
            $0.mcpToolSourceRows = [
                makeMCPRow(readyDescriptor, inspectionID: readyInspectionID),
                makeMCPRow(stalledDescriptor, inspectionID: stalledInspectionID)
            ]
        }

        await inspections.waitUntilStarted(["ready", "stalled"])
        await inspections.resolve(
            serverName: "ready",
            result: .success(.ready(tools: [readyTool], access: .public))
        )
        await store.receive(.mcpToolSourceResponse(
            serverName: "ready",
            inspectionID: readyInspectionID,
            result: .success(.ready(tools: [readyTool], access: .public))
        )) {
            $0.mcpToolSourceRows[0].state = .ready(
                tools: [readyTool],
                access: .public
            )
        }

        XCTAssertEqual(store.state.mcpToolSourceRows[1].state, .loading)

        await inspections.resolve(
            serverName: "stalled",
            result: .failure(failedError)
        )
        await store.receive(.mcpToolSourceResponse(
            serverName: "stalled",
            inspectionID: stalledInspectionID,
            result: .failure(failedError)
        )) {
            $0.mcpToolSourceRows[1].state = .failed(failedError)
        }

        XCTAssertEqual(
            store.state.mcpToolSourceRows[0].state,
            .ready(tools: [readyTool], access: .public)
        )
        await store.finish()
    }

    func testMCPConfigFailureClearsRowsWithoutReconcilingAuthorization() async {
        let fileURL = URL(fileURLWithPath: "/tmp/mcp.json")
        let error = AppError(code: .mcp(.invalidJSON))
        let previousError = AppError(code: .mcp(.processLaunchFailed))
        let descriptor = makeMCPDescriptor(serverName: "existing")
        let previousInspectionID = testUUID(10)
        let replacementInspectionID = testUUID(11)
        let uuidValues = LockedValue([replacementInspectionID])
        let spy = MCPToolSourceClient.TestSpy()
        var initialState = ToolsSettingsFeature.State()
        initialState.hasResolvedMCPRuntimeSelection = true
        initialState.mcpConfigFileURL = fileURL
        initialState.mcpConfigError = previousError
        initialState.mcpToolSourceRows = [
            makeMCPRow(
                descriptor,
                inspectionID: previousInspectionID,
                state: .failed(previousError)
            )
        ]
        let store = TestStore(initialState: initialState) {
            ToolsSettingsFeature()
        } withDependencies: {
            $0.uuid = IdGenerator {
                uuidValues.withValue { $0.removeFirst() }
            }
            $0.mcpConfigFileClient = MCPConfigFileClient(
                reload: { throw error },
                openInDefaultEditor: {}
            )
            $0.mcpToolSourceClient = spy.client
        }

        await store.send(.reloadMCPConfig) {
            $0.mcpConfigError = nil
            $0.mcpToolSourceRows = [
                makeMCPRow(
                    descriptor,
                    inspectionID: replacementInspectionID,
                    state: .failed(previousError)
                )
            ]
        }

        await store.receive(.reloadMCPConfigResponse(.failure(error))) {
            $0.mcpConfigError = error
            $0.mcpToolSourceRows = []
        }

        await store.finish()
        let invocations = await spy.recordedInvocations()
        XCTAssertEqual(invocations, [])
        XCTAssertEqual(store.state.mcpConfigFileURL, fileURL)
    }

    func testReloadReplacesCatalogAtomicallyAndRejectsStaleSourceResult() async {
        let oldFileURL = URL(fileURLWithPath: "/tmp/old-mcp.json")
        let newFileURL = URL(fileURLWithPath: "/tmp/new-mcp.json")
        let sharedDescriptor = makeMCPDescriptor(serverName: "shared")
        let removedDescriptor = makeMCPDescriptor(serverName: "removed")
        let addedDescriptor = makeMCPDescriptor(serverName: "added")
        let snapshot = makeMCPConfigSnapshot(
            fileURL: newFileURL,
            descriptors: [sharedDescriptor, addedDescriptor]
        )
        let staleSharedID = testUUID(20)
        let removedID = testUUID(21)
        let replacementSharedID = testUUID(22)
        let replacementRemovedID = testUUID(23)
        let addedID = testUUID(24)
        let currentSharedID = testUUID(25)
        let uuidValues = LockedValue([
            replacementSharedID,
            replacementRemovedID,
            addedID,
            currentSharedID
        ])
        let inspections = MCPInspectionController()
        let oldTool = makeMCPTool(name: "old-tool")
        let addedTool = makeMCPTool(name: "added-tool")
        let sharedTool = makeMCPTool(name: "shared-tool")
        var initialState = ToolsSettingsFeature.State()
        initialState.hasResolvedMCPRuntimeSelection = true
        initialState.mcpConfigFileURL = oldFileURL
        initialState.mcpToolSourceRows = [
            makeMCPRow(
                sharedDescriptor,
                inspectionID: staleSharedID,
                state: .ready(tools: [oldTool], access: .public)
            ),
            makeMCPRow(removedDescriptor, inspectionID: removedID)
        ]
        let store = TestStore(initialState: initialState) {
            ToolsSettingsFeature()
        } withDependencies: {
            $0.uuid = IdGenerator {
                uuidValues.withValue { $0.removeFirst() }
            }
            $0.mcpConfigFileClient = MCPConfigFileClient(
                reload: { snapshot },
                openInDefaultEditor: {}
            )
            $0.mcpToolSourceClient = .test(
                inspect: { descriptor in
                    try await inspections.inspect(descriptor)
                }
            )
        }

        await store.send(.reloadMCPConfig) {
            $0.mcpToolSourceRows = [
                makeMCPRow(
                    sharedDescriptor,
                    inspectionID: replacementSharedID,
                    state: .ready(tools: [oldTool], access: .public)
                ),
                makeMCPRow(
                    removedDescriptor,
                    inspectionID: replacementRemovedID
                )
            ]
        }

        await store.receive(.reloadMCPConfigResponse(.success(snapshot))) {
            $0.mcpConfigFileURL = newFileURL
            $0.mcpToolSourceRows = [
                makeMCPRow(addedDescriptor, inspectionID: addedID),
                makeMCPRow(sharedDescriptor, inspectionID: currentSharedID)
            ]
        }

        await store.send(.mcpToolSourceResponse(
            serverName: "shared",
            inspectionID: staleSharedID,
            result: .success(.authorizationRequired)
        ))

        XCTAssertEqual(
            store.state.mcpToolSourceRows.map(\.serverName),
            ["added", "shared"]
        )
        XCTAssertTrue(store.state.mcpToolSourceRows.allSatisfy { $0.state == .loading })

        await inspections.waitUntilStarted(["added", "shared"])
        await inspections.resolve(
            serverName: "added",
            result: .success(.ready(tools: [addedTool], access: .public))
        )
        await store.receive(.mcpToolSourceResponse(
            serverName: "added",
            inspectionID: addedID,
            result: .success(.ready(tools: [addedTool], access: .public))
        )) {
            $0.mcpToolSourceRows[0].state = .ready(
                tools: [addedTool],
                access: .public
            )
        }

        await inspections.resolve(
            serverName: "shared",
            result: .success(.ready(tools: [sharedTool], access: .public))
        )
        await store.receive(.mcpToolSourceResponse(
            serverName: "shared",
            inspectionID: currentSharedID,
            result: .success(.ready(tools: [sharedTool], access: .public))
        )) {
            $0.mcpToolSourceRows[1].state = .ready(
                tools: [sharedTool],
                access: .public
            )
        }

        await store.finish()
    }

    func testMCPAuthorizationActionsAreScopedToSelectedSource() async {
        let firstDescriptor = makeMCPDescriptor(serverName: "first")
        let secondDescriptor = makeMCPDescriptor(serverName: "second")
        let firstID = testUUID(30)
        let secondID = testUUID(31)
        let signInID = testUUID(32)
        let signOutID = testUUID(33)
        let uuidValues = LockedValue([signInID, signOutID])
        let authorizedTool = makeMCPTool(name: "authorized-tool")
        let spy = MCPToolSourceClient.TestSpy(
            implementation: .test(
                inspect: { _ in .authorizationRequired },
                signIn: { _ in
                    .ready(tools: [authorizedTool], access: .signedIn)
                }
            )
        )
        var initialState = ToolsSettingsFeature.State()
        initialState.hasResolvedMCPRuntimeSelection = true
        initialState.mcpToolSourceRows = [
            makeMCPRow(
                firstDescriptor,
                inspectionID: firstID,
                state: .notAuthorized
            ),
            makeMCPRow(
                secondDescriptor,
                inspectionID: secondID,
                state: .notAuthorized
            )
        ]
        let store = TestStore(initialState: initialState) {
            ToolsSettingsFeature()
        } withDependencies: {
            $0.uuid = IdGenerator {
                uuidValues.withValue { $0.removeFirst() }
            }
            $0.mcpToolSourceClient = spy.client
        }

        await store.send(.signInMCPToolSource(serverName: "first")) {
            $0.mcpToolSourceRows[0] = makeMCPRow(
                firstDescriptor,
                inspectionID: signInID
            )
        }
        await store.receive(.mcpToolSourceResponse(
            serverName: "first",
            inspectionID: signInID,
            result: .success(.ready(tools: [authorizedTool], access: .signedIn))
        )) {
            $0.mcpToolSourceRows[0].state = .ready(
                tools: [authorizedTool],
                access: .signedIn
            )
        }

        await store.send(.signOutMCPToolSource(serverName: "first")) {
            $0.mcpToolSourceRows[0] = makeMCPRow(
                firstDescriptor,
                inspectionID: signOutID
            )
        }
        await store.receive(.mcpToolSourceResponse(
            serverName: "first",
            inspectionID: signOutID,
            result: .success(.authorizationRequired)
        )) {
            $0.mcpToolSourceRows[0].state = .notAuthorized
        }

        await store.finish()
        let invocations = await spy.recordedInvocations()
        XCTAssertEqual(
            invocations,
            [
                .signIn(firstDescriptor),
                .signOut(firstDescriptor),
                .inspect(firstDescriptor)
            ]
        )
        XCTAssertEqual(store.state.mcpToolSourceRows[1].state, .notAuthorized)
    }

    func testMCPAuthorizationCancellationAllowsRetry() async {
        let descriptor = makeMCPDescriptor(serverName: "cancelled")
        let initialID = testUUID(34)
        let firstSignInID = testUUID(35)
        let retrySignInID = testUUID(36)
        let uuidValues = LockedValue([firstSignInID, retrySignInID])
        let cancellationError = AppError(code: .mcp(.authorizationCancelled))
        let spy = MCPToolSourceClient.TestSpy(
            implementation: .test(
                signIn: { _ in throw cancellationError }
            )
        )
        var initialState = ToolsSettingsFeature.State()
        initialState.hasResolvedMCPRuntimeSelection = true
        initialState.mcpToolSourceRows = [
            makeMCPRow(
                descriptor,
                inspectionID: initialID,
                state: .notAuthorized
            )
        ]
        let store = TestStore(initialState: initialState) {
            ToolsSettingsFeature()
        } withDependencies: {
            $0.uuid = IdGenerator {
                uuidValues.withValue { $0.removeFirst() }
            }
            $0.mcpToolSourceClient = spy.client
        }

        await store.send(.signInMCPToolSource(serverName: "cancelled")) {
            $0.mcpToolSourceRows[0] = makeMCPRow(
                descriptor,
                inspectionID: firstSignInID
            )
        }
        await store.receive(.mcpToolSourceResponse(
            serverName: "cancelled",
            inspectionID: firstSignInID,
            result: .failure(cancellationError)
        )) {
            $0.mcpToolSourceRows[0].state = .notAuthorized
        }

        await store.send(.signInMCPToolSource(serverName: "cancelled")) {
            $0.mcpToolSourceRows[0] = makeMCPRow(
                descriptor,
                inspectionID: retrySignInID
            )
        }
        await store.receive(.mcpToolSourceResponse(
            serverName: "cancelled",
            inspectionID: retrySignInID,
            result: .failure(cancellationError)
        )) {
            $0.mcpToolSourceRows[0].state = .notAuthorized
        }

        await store.finish()
        let invocations = await spy.recordedInvocations()
        XCTAssertEqual(
            invocations,
            [.signIn(descriptor), .signIn(descriptor)]
        )
    }

    func testMCPStaticAuthorizationDoesNotAllowSignOut() async {
        let descriptor = MCPToolSourceDescriptor(
            serverName: "static",
            config: .remote(
                MCPRemoteServerConfig(
                    url: URL(string: "https://static.example.com")!,
                    headers: ["Authorization": "Bearer literal-token"]
                )
            )
        )
        let row = makeMCPRow(
            descriptor,
            inspectionID: testUUID(37),
            state: .ready(tools: [], access: .signedIn)
        )
        let spy = MCPToolSourceClient.TestSpy()
        var initialState = ToolsSettingsFeature.State()
        initialState.hasResolvedMCPRuntimeSelection = true
        initialState.mcpToolSourceRows = [row]
        let store = TestStore(initialState: initialState) {
            ToolsSettingsFeature()
        } withDependencies: {
            $0.uuid = IdGenerator { testUUID(38) }
            $0.mcpToolSourceClient = spy.client
        }

        XCTAssertFalse(row.canSignOut)
        await store.send(.signOutMCPToolSource(serverName: "static"))
        await store.finish()
        let invocations = await spy.recordedInvocations()
        XCTAssertEqual(invocations, [])
    }

    func testMCPCallbackFailuresPreserveDetailsAndAllowRetry() async {
        let missingDescriptor = makeMCPDescriptor(serverName: "missing")
        let mismatchDescriptor = makeMCPDescriptor(serverName: "mismatch")
        let missingError = AppError(
            code: .mcp(.authorizationCallbackMissing),
            details: AppErrorDetails(["callback": "missing"])
        )
        let mismatchError = AppError(
            code: .mcp(.authorizationCallbackMismatch),
            details: AppErrorDetails(["callback": "mismatch"])
        )
        let missingRetryID = testUUID(39)
        let mismatchRetryID = testUUID(40)
        let uuidValues = LockedValue([missingRetryID, mismatchRetryID])
        let spy = MCPToolSourceClient.TestSpy(
            implementation: .test(
                signIn: { descriptor in
                    if descriptor.serverName == missingDescriptor.serverName {
                        throw missingError
                    }
                    throw mismatchError
                }
            )
        )
        var initialState = ToolsSettingsFeature.State()
        initialState.hasResolvedMCPRuntimeSelection = true
        initialState.mcpToolSourceRows = [
            makeMCPRow(
                missingDescriptor,
                inspectionID: testUUID(37),
                state: .failed(missingError)
            ),
            makeMCPRow(
                mismatchDescriptor,
                inspectionID: testUUID(38),
                state: .failed(mismatchError)
            )
        ]
        let store = TestStore(initialState: initialState) {
            ToolsSettingsFeature()
        } withDependencies: {
            $0.uuid = IdGenerator {
                uuidValues.withValue { $0.removeFirst() }
            }
            $0.mcpToolSourceClient = spy.client
        }

        XCTAssertTrue(store.state.mcpToolSourceRows.allSatisfy { $0.canSignIn })

        await store.send(.signInMCPToolSource(serverName: "missing")) {
            $0.mcpToolSourceRows[0] = makeMCPRow(
                missingDescriptor,
                inspectionID: missingRetryID
            )
        }
        await store.receive(.mcpToolSourceResponse(
            serverName: "missing",
            inspectionID: missingRetryID,
            result: .failure(missingError)
        )) {
            $0.mcpToolSourceRows[0].state = .failed(missingError)
        }

        await store.send(.signInMCPToolSource(serverName: "mismatch")) {
            $0.mcpToolSourceRows[1] = makeMCPRow(
                mismatchDescriptor,
                inspectionID: mismatchRetryID
            )
        }
        await store.receive(.mcpToolSourceResponse(
            serverName: "mismatch",
            inspectionID: mismatchRetryID,
            result: .failure(mismatchError)
        )) {
            $0.mcpToolSourceRows[1].state = .failed(mismatchError)
        }

        await store.finish()
        XCTAssertTrue(store.state.mcpToolSourceRows.allSatisfy { $0.canSignIn })
        let invocations = await spy.recordedInvocations()
        XCTAssertEqual(
            invocations,
            [.signIn(missingDescriptor), .signIn(mismatchDescriptor)]
        )
    }

    func testLocalServerLocalPreservesConfigAndAuthorizationContext() async {
        let fileURL = URL(fileURLWithPath: "/tmp/mcp.json")
        let descriptor = makeMCPDescriptor(serverName: "authorized")
        let initialID = testUUID(40)
        let serverID = testUUID(41)
        let localReloadID = testUUID(42)
        let inspectedID = testUUID(43)
        let uuidValues = LockedValue([serverID, localReloadID, inspectedID])
        let authorizedTool = makeMCPTool(name: "authorized-tool")
        let snapshot = makeMCPConfigSnapshot(
            fileURL: fileURL,
            descriptors: [descriptor]
        )
        let inspections = MCPInspectionController()
        let spy = MCPToolSourceClient.TestSpy(
            implementation: .test(
                inspect: { descriptor in
                    try await inspections.inspect(descriptor)
                }
            )
        )
        var initialState = ToolsSettingsFeature.State()
        initialState.hasResolvedMCPRuntimeSelection = true
        initialState.mcpConfigFileURL = fileURL
        initialState.mcpToolSourceRows = [
            makeMCPRow(
                descriptor,
                inspectionID: initialID,
                state: .ready(tools: [authorizedTool], access: .signedIn)
            )
        ]
        let store = TestStore(initialState: initialState) {
            ToolsSettingsFeature()
        } withDependencies: {
            $0.uuid = IdGenerator {
                uuidValues.withValue { $0.removeFirst() }
            }
            $0.mcpConfigFileClient = MCPConfigFileClient(
                reload: { snapshot },
                openInDefaultEditor: {}
            )
            $0.mcpToolSourceClient = spy.client
        }

        await store.send(.mcpRuntimeSelectionChanged(.server)) {
            $0.mcpRuntimeSelection = .server
            $0.mcpToolSourceRows = [
                makeMCPRow(
                    descriptor,
                    inspectionID: serverID,
                    state: .ready(tools: [authorizedTool], access: .signedIn)
                )
            ]
        }

        let serverInvocations = await spy.recordedInvocations()
        XCTAssertEqual(serverInvocations, [])
        XCTAssertEqual(store.state.mcpConfigFileURL, fileURL)

        await store.send(.mcpToolSourceResponse(
            serverName: "authorized",
            inspectionID: initialID,
            result: .success(.authorizationRequired)
        ))

        await store.send(.mcpRuntimeSelectionChanged(.local)) {
            $0.mcpRuntimeSelection = .local
        }
        await store.receive(.reloadMCPConfig) {
            $0.mcpToolSourceRows = [
                makeMCPRow(
                    descriptor,
                    inspectionID: localReloadID,
                    state: .ready(tools: [authorizedTool], access: .signedIn)
                )
            ]
        }
        await store.receive(.reloadMCPConfigResponse(.success(snapshot))) {
            $0.mcpToolSourceRows = [
                makeMCPRow(descriptor, inspectionID: inspectedID)
            ]
        }

        await inspections.waitUntilStarted(["authorized"])
        await store.send(.mcpToolSourceResponse(
            serverName: "authorized",
            inspectionID: serverID,
            result: .success(.authorizationRequired)
        ))
        XCTAssertEqual(store.state.mcpToolSourceRows[0].state, .loading)

        await inspections.resolve(
            serverName: "authorized",
            result: .success(
                .ready(tools: [authorizedTool], access: .signedIn)
            )
        )
        await store.receive(.mcpToolSourceResponse(
            serverName: "authorized",
            inspectionID: inspectedID,
            result: .success(.ready(tools: [authorizedTool], access: .signedIn))
        )) {
            $0.mcpToolSourceRows[0].state = .ready(
                tools: [authorizedTool],
                access: .signedIn
            )
        }

        await store.finish()
        let invocations = await spy.recordedInvocations()
        XCTAssertEqual(
            invocations,
            [
                .reconcileAuthorization([descriptor]),
                .inspect(descriptor)
            ]
        )
        XCTAssertEqual(store.state.mcpConfigFileURL, fileURL)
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

private actor MCPInspectionController {
    private struct StartWaiter {
        let serverNames: Set<String>
        let continuation: CheckedContinuation<Void, Never>
    }

    private var continuations: [
        String: CheckedContinuation<MCPToolSourceInspection, any Error>
    ] = [:]
    private var startedServerNames: Set<String> = []
    private var startWaiters: [StartWaiter] = []

    func inspect(
        _ descriptor: MCPToolSourceDescriptor
    ) async throws -> MCPToolSourceInspection {
        try await withCheckedThrowingContinuation { continuation in
            startedServerNames.insert(descriptor.serverName)
            continuations[descriptor.serverName] = continuation
            resumeSatisfiedStartWaiters()
        }
    }

    func waitUntilStarted(_ serverNames: Set<String>) async {
        guard serverNames.isSubset(of: startedServerNames) == false else {
            return
        }
        await withCheckedContinuation { continuation in
            startWaiters.append(
                StartWaiter(
                    serverNames: serverNames,
                    continuation: continuation
                )
            )
        }
    }

    func resolve(
        serverName: String,
        result: Result<MCPToolSourceInspection, AppError>
    ) {
        guard let continuation = continuations.removeValue(forKey: serverName) else {
            return
        }
        switch result {
        case let .success(inspection):
            continuation.resume(returning: inspection)
        case let .failure(error):
            continuation.resume(throwing: error)
        }
    }

    private func resumeSatisfiedStartWaiters() {
        var pending: [StartWaiter] = []
        for waiter in startWaiters {
            if waiter.serverNames.isSubset(of: startedServerNames) {
                waiter.continuation.resume()
            } else {
                pending.append(waiter)
            }
        }
        startWaiters = pending
    }
}

private func makeMCPDescriptor(serverName: String) -> MCPToolSourceDescriptor {
    MCPToolSourceDescriptor(
        serverName: serverName,
        config: .remote(
            MCPRemoteServerConfig(
                url: URL(string: "https://\(serverName).example.com")!
            )
        )
    )
}

private func makeMCPConfigSnapshot(
    fileURL: URL,
    descriptors: [MCPToolSourceDescriptor]
) -> MCPConfigFileSnapshot {
    MCPConfigFileSnapshot(
        fileURL: fileURL,
        config: MCPConfig(
            servers: Dictionary(
                uniqueKeysWithValues: descriptors.map {
                    ($0.serverName, $0.config)
                }
            )
        )
    )
}

private func makeMCPRow(
    _ descriptor: MCPToolSourceDescriptor,
    inspectionID: UUID,
    state: MCPToolSourceRowState = .loading
) -> MCPToolSourceRow {
    var row = MCPToolSourceRow(
        inspecting: descriptor,
        inspectionID: inspectionID
    )
    row.state = state
    return row
}

private func makeMCPTool(name: String) -> Tool {
    Tool(name: name, description: nil, inputSchema: [:])
}

private func testUUID(_ value: Int) -> UUID {
    UUID(
        uuidString: String(
            format: "00000000-0000-0000-0000-%012d",
            value
        )
    )!
}
