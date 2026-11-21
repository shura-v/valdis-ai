import Foundation
import MCP
import XCTest

@testable import Valdis

final class MCPToolCatalogTests: XCTestCase {
    func testInspectionsPublishProgressivelyAndIndependently() async {
        let inspections = MCPInspectionController()
        let readyTool = makeMCPTool(name: "ready-tool")
        let failedError = AppError(code: .mcp(.initializationFailed))
        let catalog = makeCatalog(
            config: configResult([
                makeMCPDescriptor(serverName: "ready"),
                makeMCPDescriptor(serverName: "stalled")
            ]),
            sourceClient: .test(inspect: { try await inspections.inspect($0) })
        )

        await catalog.setRuntimeSelection(.local)
        await inspections.waitUntilStarted(["ready", "stalled"])
        await inspections.resolve(
            serverName: "ready",
            result: .success(.ready(tools: [readyTool], access: .public))
        )
        let progressive = await waitForSnapshot(catalog) {
            $0.rows.first?.state == .ready(tools: [readyTool], access: .public)
        }

        XCTAssertEqual(
            progressive?.rows.map(\.state),
            [.ready(tools: [readyTool], access: .public), .loading]
        )

        await inspections.resolve(serverName: "stalled", result: .failure(failedError))
        let final = await waitForSnapshot(catalog) {
            $0.rows.last?.state == .failed(failedError)
        }

        XCTAssertEqual(
            final?.rows.map(\.state),
            [.ready(tools: [readyTool], access: .public), .failed(failedError)]
        )
    }

    func testConfigFailureClearsRowsWithoutReconcilingAuthorization() async {
        let descriptor = makeMCPDescriptor(serverName: "existing")
        let error = AppError(code: .mcp(.invalidJSON))
        let config = configResult([descriptor])
        let spy = MCPToolSourceClient.TestSpy()
        let catalog = makeCatalog(config: config, sourceClient: spy.client)
        await catalog.setRuntimeSelection(.local)
        _ = await waitForSnapshot(catalog) {
            $0.rows.first?.state == .ready(tools: [], access: .public)
        }

        config.set(.failure(error))
        await catalog.reload()
        let snapshot = await currentSnapshot(catalog)

        XCTAssertEqual(
            snapshot,
            MCPToolCatalogSnapshot(configFileURL: configFileURL, configError: error, rows: [])
        )
        let invocations = await spy.recordedInvocations()
        XCTAssertEqual(
            invocations,
            [.reconcileAuthorization([descriptor]), .inspect(descriptor)]
        )
    }

    func testReloadReplacesRowsAndRejectsStaleSourceResult() async {
        let shared = makeMCPDescriptor(serverName: "shared")
        let removed = makeMCPDescriptor(serverName: "removed")
        let added = makeMCPDescriptor(serverName: "added")
        let newFileURL = URL(fileURLWithPath: "/tmp/new-mcp.json")
        let sharedTool = makeMCPTool(name: "shared-tool")
        let addedTool = makeMCPTool(name: "added-tool")
        let config = configResult([shared, removed])
        let inspections = MCPInspectionController()
        let catalog = makeCatalog(
            config: config,
            sourceClient: .test(inspect: { try await inspections.inspect($0) })
        )
        await catalog.setRuntimeSelection(.local)
        await inspections.waitUntilStarted(["shared", "removed"])

        config.set(.success(makeMCPConfigSnapshot(fileURL: newFileURL, descriptors: [added, shared])))
        await catalog.reload()
        await inspections.waitUntilStarted(["added": 1, "shared": 2])
        // The first reload's inspections finish after their rows were replaced.
        await inspections.resolve(serverName: "removed", result: .success(.authorizationRequired))
        await inspections.resolve(serverName: "shared", result: .success(.authorizationRequired))
        await inspections.resolve(
            serverName: "shared",
            result: .success(.ready(tools: [sharedTool], access: .public))
        )
        await inspections.resolve(
            serverName: "added",
            result: .success(.ready(tools: [addedTool], access: .public))
        )
        let final = await waitForSnapshot(catalog) { snapshot in
            snapshot.rows.allSatisfy { row in
                if case .ready = row.state { return true }
                return false
            }
        }

        XCTAssertEqual(final?.configFileURL, newFileURL)
        XCTAssertEqual(final?.rows.map(\.serverName), ["added", "shared"])
        XCTAssertEqual(
            final?.rows.map(\.state),
            [
                .ready(tools: [addedTool], access: .public),
                .ready(tools: [sharedTool], access: .public)
            ]
        )
    }

    func testServerRuntimeCancelsInspectionsWithoutReconcilingAuthorization() async {
        let descriptor = makeMCPDescriptor(serverName: "source")
        let cancelled = expectation(description: "Inspection cancelled")
        let spy = MCPToolSourceClient.TestSpy(
            implementation: .test(inspect: { _ in
                do {
                    try await Task.sleep(for: .seconds(60))
                } catch {
                    cancelled.fulfill()
                    throw error
                }
                return .authorizationRequired
            })
        )
        let catalog = makeCatalog(config: configResult([descriptor]), sourceClient: spy.client)
        await catalog.setRuntimeSelection(.local)

        await catalog.setRuntimeSelection(.server)
        await fulfillment(of: [cancelled], timeout: 5)
        await catalog.reload()

        let snapshot = await currentSnapshot(catalog)
        XCTAssertEqual(snapshot.configFileURL, configFileURL)
        XCTAssertEqual(snapshot.rows.map(\.serverName), ["source"])
        let invocations = await spy.recordedInvocations()
        XCTAssertEqual(
            invocations,
            [.reconcileAuthorization([descriptor]), .inspect(descriptor)]
        )
    }

    func testReturningToLocalRuntimeReloadsAndReinspects() async {
        let descriptor = makeMCPDescriptor(serverName: "authorized")
        let tool = makeMCPTool(name: "authorized-tool")
        let ready = MCPToolSourceRowState.ready(tools: [tool], access: .signedIn)
        let spy = MCPToolSourceClient.TestSpy(
            implementation: .test(inspect: { _ in .ready(tools: [tool], access: .signedIn) })
        )
        let catalog = makeCatalog(config: configResult([descriptor]), sourceClient: spy.client)
        await catalog.setRuntimeSelection(.local)
        _ = await waitForSnapshot(catalog) { $0.rows.first?.state == ready }

        await catalog.setRuntimeSelection(.server)
        let serverSnapshot = await currentSnapshot(catalog)
        await catalog.setRuntimeSelection(.local)
        let localSnapshot = await waitForSnapshot(catalog) { $0.rows.first?.state == ready }

        XCTAssertEqual(serverSnapshot.rows.map(\.state), [ready])
        XCTAssertNotNil(localSnapshot)
        let invocations = await spy.recordedInvocations()
        XCTAssertEqual(
            invocations,
            [
                .reconcileAuthorization([descriptor]),
                .inspect(descriptor),
                .reconcileAuthorization([descriptor]),
                .inspect(descriptor)
            ]
        )
    }

    func testAuthorizationActionsAreScopedToSelectedSource() async {
        let first = makeMCPDescriptor(serverName: "first")
        let second = makeMCPDescriptor(serverName: "second")
        let tool = makeMCPTool(name: "authorized-tool")
        let spy = MCPToolSourceClient.TestSpy(
            implementation: .test(
                inspect: { _ in .authorizationRequired },
                signIn: { _ in .ready(tools: [tool], access: .signedIn) }
            )
        )
        let catalog = makeCatalog(config: configResult([first, second]), sourceClient: spy.client)
        await catalog.setRuntimeSelection(.local)
        _ = await waitForSnapshot(catalog) {
            $0.rows.map(\.state) == [.notAuthorized, .notAuthorized]
        }

        await catalog.signIn(serverName: "first")
        let signedIn = await waitForSnapshot(catalog) {
            $0.rows.first?.state == .ready(tools: [tool], access: .signedIn)
        }
        await catalog.signOut(serverName: "first")
        let signedOut = await waitForSnapshot(catalog) {
            $0.rows.first?.state == .notAuthorized
        }

        XCTAssertEqual(signedIn?.rows.last?.state, .notAuthorized)
        XCTAssertEqual(signedOut?.rows.last?.state, .notAuthorized)
        let invocations = await spy.recordedInvocations()
        XCTAssertEqual(
            Array(invocations.dropFirst(3)),
            [.signIn(first), .signOut(first), .inspect(first)]
        )
    }

    func testCancelledAndFailedSignInsKeepDetailsAndAllowRetry() async {
        let cancelled = makeMCPDescriptor(serverName: "cancelled")
        let mismatch = makeMCPDescriptor(serverName: "mismatch")
        let mismatchError = AppError(
            code: .mcp(.authorizationCallbackMismatch),
            details: AppErrorDetails(["callback": "mismatch"])
        )
        let spy = MCPToolSourceClient.TestSpy(
            implementation: .test(
                inspect: { _ in .authorizationRequired },
                signIn: { descriptor in
                    if descriptor.serverName == cancelled.serverName {
                        throw AppError(code: .mcp(.authorizationCancelled))
                    }
                    throw mismatchError
                }
            )
        )
        let catalog = makeCatalog(config: configResult([cancelled, mismatch]), sourceClient: spy.client)
        await catalog.setRuntimeSelection(.local)
        _ = await waitForSnapshot(catalog) {
            $0.rows.map(\.state) == [.notAuthorized, .notAuthorized]
        }

        for _ in 0..<2 {
            await catalog.signIn(serverName: "cancelled")
            _ = await waitForSnapshot(catalog) { $0.rows.first?.state == .notAuthorized }
        }
        await catalog.signIn(serverName: "mismatch")
        let failed = await waitForSnapshot(catalog) {
            $0.rows.last?.state == .failed(mismatchError)
        }

        XCTAssertEqual(failed?.rows.map(\.canSignIn), [true, true])
        let invocations = await spy.recordedInvocations()
        XCTAssertEqual(
            Array(invocations.dropFirst(3)),
            [.signIn(cancelled), .signIn(cancelled), .signIn(mismatch)]
        )
    }

    func testStaticAuthorizationHeaderDoesNotAllowSignOut() async {
        let descriptor = MCPToolSourceDescriptor(
            serverName: "static",
            config: MCPRemoteServerConfig(
                url: URL(string: "https://static.example.com")!,
                headers: ["Authorization": "Bearer literal-token"]
            )
        )
        let spy = MCPToolSourceClient.TestSpy(
            implementation: .test(inspect: { _ in .ready(tools: [], access: .signedIn) })
        )
        let catalog = makeCatalog(config: configResult([descriptor]), sourceClient: spy.client)
        await catalog.setRuntimeSelection(.local)
        _ = await waitForSnapshot(catalog) {
            $0.rows.first?.state == .ready(tools: [], access: .signedIn)
        }

        await catalog.signOut(serverName: "static")

        let invocations = await spy.recordedInvocations()
        XCTAssertEqual(invocations, [.reconcileAuthorization([descriptor]), .inspect(descriptor)])
    }

    func testDisabledSourceStaysDisabledAfterRelaunchWithoutInspection() async {
        let disabled = makeMCPDescriptor(serverName: "off")
        let enabled = makeMCPDescriptor(serverName: "on")
        let spy = MCPToolSourceClient.TestSpy()
        let catalog = makeCatalog(
            config: configResult([disabled, enabled]),
            sourceClient: spy.client,
            disabledServers: LockedValue(["off"])
        )

        await catalog.setRuntimeSelection(.local)
        let snapshot = await waitForSnapshot(catalog) {
            $0.rows.last?.state == .ready(tools: [], access: .public)
        }

        XCTAssertEqual(
            snapshot?.rows.map(\.state),
            [.disabled, .ready(tools: [], access: .public)]
        )
        let invocations = await spy.recordedInvocations()
        XCTAssertEqual(
            invocations,
            [.reconcileAuthorization([disabled, enabled]), .inspect(enabled)]
        )
    }

    func testDisablingKeepsAuthorizationAndEnablingReinspects() async {
        let descriptor = makeMCPDescriptor(serverName: "source")
        let ready = MCPToolSourceRowState.ready(tools: [], access: .signedIn)
        let disabledServers = LockedValue<[String]?>(nil)
        let spy = MCPToolSourceClient.TestSpy(
            implementation: .test(inspect: { _ in .ready(tools: [], access: .signedIn) })
        )
        let catalog = makeCatalog(
            config: configResult([descriptor]),
            sourceClient: spy.client,
            disabledServers: disabledServers
        )
        await catalog.setRuntimeSelection(.local)
        _ = await waitForSnapshot(catalog) { $0.rows.first?.state == ready }

        await catalog.setEnabled(serverName: "source", false)
        let disabledSnapshot = await currentSnapshot(catalog)
        let storedAfterDisable = disabledServers.get()
        await catalog.setEnabled(serverName: "source", true)
        let enabledSnapshot = await waitForSnapshot(catalog) { $0.rows.first?.state == ready }

        XCTAssertEqual(disabledSnapshot.rows.map(\.state), [.disabled])
        XCTAssertEqual(storedAfterDisable, ["source"])
        XCTAssertNotNil(enabledSnapshot)
        XCTAssertNil(disabledServers.get())
        let invocations = await spy.recordedInvocations()
        XCTAssertEqual(
            invocations,
            [.reconcileAuthorization([descriptor]), .inspect(descriptor), .inspect(descriptor)]
        )
    }

    func testReadySourcesAdvertiseToolsUnderPrefixedNames() async {
        let schema: Value = .object(["type": .string("object")])
        let tool = Tool(
            name: "search",
            title: "Search docs",
            description: "Searches the docs",
            inputSchema: schema
        )
        let catalog = makeCatalog(
            config: configResult([makeMCPDescriptor(serverName: "docs")]),
            sourceClient: .test(inspect: { _ in .ready(tools: [tool], access: .public) })
        )
        await catalog.setRuntimeSelection(.local)
        _ = await waitForSnapshot(catalog) {
            $0.rows.first?.state == .ready(tools: [tool], access: .public)
        }

        let localTools = await catalog.advertisedTools()
        await catalog.setRuntimeSelection(.server)
        let serverTools = await catalog.advertisedTools()

        XCTAssertEqual(
            localTools,
            [
                ToolDefinitionDTO(
                    id: "docs__search",
                    name: "docs__search",
                    display_name: "Search docs",
                    description: "Searches the docs",
                    input_schema: .object(["type": .string("object")]),
                    enabled: true
                )
            ]
        )
        XCTAssertEqual(serverTools, [])
    }

    func testEncodingSchemaPreservesNumericConstraintsOutsideIntRange() throws {
        let minimum = Double(Int.min).nextDown
        let maximum = -Double(Int.min)
        let schema = JSONValue(mcpValue: .object([
            "minimum": .double(minimum),
            "maximum": .double(maximum),
            "default": .int(42),
            "multipleOf": .double(0.25)
        ]))

        let data = try schema.encodedData()
        let numbers = try JSONDecoder().decode([String: Double].self, from: data)

        XCTAssertEqual(numbers, ["minimum": minimum, "maximum": maximum, "default": 42, "multipleOf": 0.25])
    }

    func testInvalidAndConflictingToolNamesStayInRowButAreNotAdvertised() async {
        let longName = String(repeating: "x", count: 61)
        let catalog = makeCatalog(
            config: configResult([
                makeMCPDescriptor(serverName: "a"),
                makeMCPDescriptor(serverName: "a_")
            ]),
            sourceClient: .test(inspect: { descriptor in
                switch descriptor.serverName {
                case "a":
                    // "a__" + 61 characters is 64, the longest valid name.
                    return .ready(
                        tools: ["_b", "search.v2", longName, longName + "x"].map(makeMCPTool),
                        access: .public
                    )
                default:
                    // "a___b" is already claimed by source "a".
                    return .ready(tools: [makeMCPTool(name: "b")], access: .public)
                }
            })
        )
        await catalog.setRuntimeSelection(.local)
        let snapshot = await waitForSnapshot(catalog) { snapshot in
            snapshot.rows.allSatisfy { row in
                if case .ready = row.state { return true }
                return false
            }
        }
        let advertisedTools = await catalog.advertisedTools()

        XCTAssertEqual(
            snapshot?.toolEntries.map { [$0.serverName, $0.tool.name, "\($0.availability)"] },
            [
                ["a", "_b", "advertised"],
                ["a", "search.v2", "invalidName"],
                ["a", longName, "advertised"],
                ["a", longName + "x", "invalidName"],
                ["a_", "b", "nameConflict"]
            ]
        )
        XCTAssertEqual(advertisedTools.map(\.name), ["a___b", "a__" + longName])
    }

    func testRuntimeSelectionDriverFollowsLlmProviderKind() async {
        let descriptor = makeMCPDescriptor(serverName: "source")
        let inspectionCount = LockedValue(0)
        let firstInspectionStarted = expectation(description: "First inspection started")
        let firstInspectionCancelled = expectation(description: "First inspection cancelled")
        let secondInspectionStarted = expectation(description: "Second inspection started")
        let spy = MCPToolSourceClient.TestSpy(
            implementation: .test(inspect: { _ in
                let count = inspectionCount.withValue { count in
                    count += 1
                    return count
                }
                guard count == 1 else {
                    secondInspectionStarted.fulfill()
                    return .ready(tools: [], access: .public)
                }
                firstInspectionStarted.fulfill()
                do {
                    try await Task.sleep(for: .seconds(60))
                } catch {
                    firstInspectionCancelled.fulfill()
                    throw error
                }
                return .authorizationRequired
            })
        )
        let catalog = makeCatalog(config: configResult([descriptor]), sourceClient: spy.client)
        let (llmStates, llmStatesContinuation) = AsyncStream.makeStream(of: SessionState.self)
        var capabilitySessions = CapabilitySessionsClient.noop
        capabilitySessions.observeStream = { _, _ in llmStates }
        let driver = Task {
            await MCPRuntimeSelectionDriver.run(
                capabilitySessions: capabilitySessions,
                toolCatalog: .test(setRuntimeSelection: { await catalog.setRuntimeSelection($0) })
            )
        }

        llmStatesContinuation.yield(makeLlmState(kind: .http))
        await fulfillment(of: [firstInspectionStarted], timeout: 5)
        llmStatesContinuation.yield(makeLlmState(kind: .serverBacked))
        await fulfillment(of: [firstInspectionCancelled], timeout: 5)
        llmStatesContinuation.yield(makeLlmState(kind: .http))
        await fulfillment(of: [secondInspectionStarted], timeout: 5)
        llmStatesContinuation.finish()
        await driver.value

        let invocations = await spy.recordedInvocations()
        XCTAssertEqual(
            invocations,
            [
                .reconcileAuthorization([descriptor]),
                .inspect(descriptor),
                .reconcileAuthorization([descriptor]),
                .inspect(descriptor)
            ]
        )
    }

    func testCallSendsOriginalToolNameAndReturnsTextOutput() async throws {
        let descriptor = makeMCPDescriptor(serverName: "docs")
        let spy = MCPToolSourceClient.TestSpy(
            implementation: .test(
                inspect: { _ in .ready(tools: [makeMCPTool(name: "search")], access: .public) },
                call: { _, _, _ in
                    CallTool.Result(content: [
                        .text(text: "found", annotations: nil, _meta: nil),
                        .image(data: "AAAA", mimeType: "image/png", annotations: nil, _meta: nil),
                        .resource(resource: .binary(Data([1]), uri: "file:///a.pdf", mimeType: "application/pdf"))
                    ])
                }
            )
        )
        let catalog = await makeReadyCatalog([descriptor], sourceClient: spy.client)
        let request = makeCallRequest(
            "docs__search",
            arguments: .object(["query": .string("x"), "limit": .number(3)])
        )

        let outcome = try await catalog.call(request)

        XCTAssertEqual(
            outcome,
            .success(
                ToolExecutionResult(
                    toolCallID: request.toolCallID,
                    toolName: "docs__search",
                    output: .string("found\n[image image/png]\n[resource application/pdf]")
                )
            )
        )
        let invocations = await spy.recordedInvocations()
        XCTAssertEqual(
            invocations.last,
            .call(descriptor, toolName: "search", arguments: ["query": .string("x"), "limit": .int(3)])
        )
    }

    func testToolErrorResultIsRecoverableWithReturnedContent() async throws {
        let catalog = await makeReadyCatalog(
            [makeMCPDescriptor(serverName: "docs")],
            sourceClient: .test(
                inspect: { _ in .ready(tools: [makeMCPTool(name: "search")], access: .public) },
                call: { _, _, _ in
                    CallTool.Result(
                        content: [.text(text: "quota exceeded", annotations: nil, _meta: nil)],
                        isError: true
                    )
                }
            )
        )
        let request = makeCallRequest("docs__search")

        let outcome = try await catalog.call(request)

        XCTAssertEqual(
            outcome,
            .recoverable(
                result: ToolExecutionResult(
                    toolCallID: request.toolCallID,
                    toolName: "docs__search",
                    output: .string("quota exceeded")
                ),
                appError: makeCallError(.mcp(.toolCallReturnedError))
            )
        )
    }

    func testAuthorizationRequiredCallMarksSourceNotAuthorized() async throws {
        let catalog = await makeReadyCatalog(
            [makeMCPDescriptor(serverName: "docs")],
            sourceClient: .test(
                inspect: { _ in .ready(tools: [makeMCPTool(name: "search")], access: .signedIn) },
                call: { _, _, _ in
                    throw AppError(
                        code: .mcp(.authorizationRequired),
                        details: AppErrorDetails(["server": "docs"])
                    )
                }
            )
        )

        let outcome = try await catalog.call(makeCallRequest("docs__search"))

        XCTAssertEqual(outcome, .failure(makeCallError(.mcp(.authorizationRequired))))
        let snapshot = await currentSnapshot(catalog)
        XCTAssertEqual(snapshot.rows.map(\.state), [.notAuthorized])
        let advertisedTools = await catalog.advertisedTools()
        XCTAssertEqual(advertisedTools, [])
    }

    func testCallFailureKeepsSourceReady() async throws {
        let tools = [makeMCPTool(name: "search")]
        let catalog = await makeReadyCatalog(
            [makeMCPDescriptor(serverName: "docs")],
            sourceClient: .test(
                inspect: { _ in .ready(tools: tools, access: .public) },
                call: { _, _, _ in
                    throw AppError(
                        code: .mcp(.toolCallFailed),
                        details: AppErrorDetails(["server": "docs"])
                    )
                }
            )
        )

        let outcome = try await catalog.call(makeCallRequest("docs__search"))

        XCTAssertEqual(outcome, .failure(makeCallError(.mcp(.toolCallFailed))))
        let snapshot = await currentSnapshot(catalog)
        XCTAssertEqual(snapshot.rows.map(\.state), [.ready(tools: tools, access: .public)])
    }

    func testUnavailableToolsAndInvalidArgumentsFailWithoutOpeningSession() async throws {
        let spy = MCPToolSourceClient.TestSpy(
            implementation: .test(inspect: { _ in
                .ready(tools: [makeMCPTool(name: "search")], access: .public)
            })
        )
        let catalog = await makeReadyCatalog(
            [makeMCPDescriptor(serverName: "docs"), makeMCPDescriptor(serverName: "off")],
            sourceClient: spy.client,
            disabledServers: ["off"]
        )

        let disabledOutcome = try await catalog.call(makeCallRequest("off__search"))
        let invalidArgumentsOutcome = try await catalog.call(
            makeCallRequest("docs__search", arguments: .string("x"))
        )
        let unknownOutcome = try await catalog.call(makeCallRequest("missing__search"))
        await catalog.setRuntimeSelection(.server)
        let serverRuntimeOutcome = try await catalog.call(makeCallRequest("docs__search"))

        XCTAssertEqual(
            disabledOutcome,
            .failure(makeCallError(.mcp(.toolUnavailable), serverName: "off"))
        )
        XCTAssertEqual(invalidArgumentsOutcome, .failure(makeCallError(.mcp(.toolArgumentsInvalid))))
        XCTAssertNil(unknownOutcome)
        XCTAssertEqual(serverRuntimeOutcome, .failure(makeCallError(.mcp(.toolUnavailable))))
        let invocations = await spy.recordedInvocations()
        XCTAssertFalse(invocations.contains { invocation in
            if case .call = invocation { return true }
            return false
        })
    }
}

private let configFileURL = URL(fileURLWithPath: "/tmp/mcp.json")

private func configResult(
    _ descriptors: [MCPToolSourceDescriptor]
) -> LockedValue<Result<MCPConfigFileSnapshot, AppError>> {
    LockedValue(.success(makeMCPConfigSnapshot(fileURL: configFileURL, descriptors: descriptors)))
}

private func makeCatalog(
    config: LockedValue<Result<MCPConfigFileSnapshot, AppError>>,
    sourceClient: MCPToolSourceClient,
    disabledServers: LockedValue<[String]?> = LockedValue(nil)
) -> MCPToolCatalog {
    var defaults = DefaultsClient.testValue
    defaults.getStringArray = { _ in disabledServers.get() }
    defaults.setStringArray = { value, _ in disabledServers.set(value) }
    return MCPToolCatalog(
        configFileClient: MCPConfigFileClient(
            reload: { try config.get().get() },
            openInDefaultEditor: {}
        ),
        sourceClient: sourceClient,
        defaults: defaults,
        toolCatalogInvalidation: .testValue
    )
}

private func currentSnapshot(_ catalog: MCPToolCatalog) async -> MCPToolCatalogSnapshot {
    for await snapshot in await catalog.snapshots() {
        return snapshot
    }
    return MCPToolCatalogSnapshot()
}

/// Returns the first published snapshot matching `predicate`, failing after a timeout.
private func waitForSnapshot(
    _ catalog: MCPToolCatalog,
    file: StaticString = #filePath,
    line: UInt = #line,
    where predicate: @escaping @Sendable (MCPToolCatalogSnapshot) -> Bool
) async -> MCPToolCatalogSnapshot? {
    let snapshots = await catalog.snapshots()
    let match = await withTaskGroup(of: MCPToolCatalogSnapshot?.self) { group in
        group.addTask {
            for await snapshot in snapshots where predicate(snapshot) {
                return snapshot
            }
            return nil
        }
        group.addTask {
            try? await Task.sleep(for: .seconds(5))
            return nil
        }
        let first = await group.next() ?? nil
        group.cancelAll()
        return first
    }
    if match == nil {
        XCTFail("Timed out waiting for an MCP catalog snapshot", file: file, line: line)
    }
    return match
}

/// A local-runtime catalog whose enabled sources have finished inspection.
private func makeReadyCatalog(
    _ descriptors: [MCPToolSourceDescriptor],
    sourceClient: MCPToolSourceClient,
    disabledServers: [String]? = nil
) async -> MCPToolCatalog {
    let catalog = makeCatalog(
        config: configResult(descriptors),
        sourceClient: sourceClient,
        disabledServers: LockedValue(disabledServers)
    )
    await catalog.setRuntimeSelection(.local)
    _ = await waitForSnapshot(catalog) { snapshot in
        snapshot.rows.allSatisfy { row in
            switch row.state {
            case .ready, .disabled: true
            default: false
            }
        }
    }
    return catalog
}

private func makeCallRequest(
    _ toolName: String,
    arguments: JSONValue = .object([:])
) -> ToolExecutionRequest {
    ToolExecutionRequest(toolCallID: UUID(), toolName: toolName, arguments: arguments)
}

private func makeCallError(
    _ code: AppErrorCode,
    serverName: String = "docs",
    toolName: String = "search"
) -> AppError {
    AppError(code: code, details: AppErrorDetails(["server": serverName, "tool": toolName]))
}

private func makeLlmState(kind: ProviderKind) -> SessionState {
    SessionState(
        capability: .llm,
        provider: ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: kind,
            label: "LLM",
            baseURL: "https://example.invalid",
            apiType: kind == .http ? .completions : nil
        ),
        phase: .connected,
        failure: nil
    )
}
