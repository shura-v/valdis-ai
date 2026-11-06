import Dependencies

struct MCPToolCatalogClient: Sendable {
    var rows: @Sendable () async -> AsyncStream<MCPToolCatalogSnapshot>
    var reload: @Sendable () async -> Void
    var setEnabled: @Sendable (_ serverName: String, _ isEnabled: Bool) async -> Void
    var signIn: @Sendable (_ serverName: String) async -> Void
    var signOut: @Sendable (_ serverName: String) async -> Void
    var setRuntimeSelection: @Sendable (MCPRuntimeSelection) async -> Void
    var advertisedTools: @Sendable () async -> [ToolDefinitionDTO]
    /// `nil` when the name belongs to no MCP source.
    var call: @Sendable (ToolExecutionRequest) async throws -> ToolExecutionOutcome?
}

extension MCPToolCatalogClient {
    static func live(
        configFileClient: MCPConfigFileClient,
        sourceClient: MCPToolSourceClient,
        defaults: DefaultsClient,
        toolCatalogInvalidation: ClientToolCatalogInvalidationClient
    ) -> Self {
        let catalog = MCPToolCatalog(
            configFileClient: configFileClient,
            sourceClient: sourceClient,
            defaults: defaults,
            toolCatalogInvalidation: toolCatalogInvalidation
        )
        return Self(
            rows: { await catalog.snapshots() },
            reload: { await catalog.reload() },
            setEnabled: { serverName, isEnabled in
                await catalog.setEnabled(serverName: serverName, isEnabled)
            },
            signIn: { serverName in await catalog.signIn(serverName: serverName) },
            signOut: { serverName in await catalog.signOut(serverName: serverName) },
            setRuntimeSelection: { selection in
                await catalog.setRuntimeSelection(selection)
            },
            advertisedTools: { await catalog.advertisedTools() },
            call: { request in try await catalog.call(request) }
        )
    }

    static let noop = Self.test()

    static func test(
        rows: @escaping @Sendable () async -> AsyncStream<MCPToolCatalogSnapshot> = {
            AsyncStream { $0.finish() }
        },
        reload: @escaping @Sendable () async -> Void = {},
        setEnabled: @escaping @Sendable (String, Bool) async -> Void = { _, _ in },
        signIn: @escaping @Sendable (String) async -> Void = { _ in },
        signOut: @escaping @Sendable (String) async -> Void = { _ in },
        setRuntimeSelection: @escaping @Sendable (MCPRuntimeSelection) async -> Void = { _ in },
        advertisedTools: @escaping @Sendable () async -> [ToolDefinitionDTO] = { [] },
        call: @escaping @Sendable (ToolExecutionRequest) async throws -> ToolExecutionOutcome? = { _ in nil }
    ) -> Self {
        Self(
            rows: rows,
            reload: reload,
            setEnabled: setEnabled,
            signIn: signIn,
            signOut: signOut,
            setRuntimeSelection: setRuntimeSelection,
            advertisedTools: advertisedTools,
            call: call
        )
    }
}

private enum MCPToolCatalogClientKey: DependencyKey {
    static let liveValue: MCPToolCatalogClient = {
        let dependencies = DependencyValues()
        return MCPToolCatalogClient.live(
            configFileClient: dependencies.mcpConfigFileClient,
            sourceClient: dependencies.mcpToolSourceClient,
            defaults: dependencies.defaults,
            toolCatalogInvalidation: dependencies.clientToolCatalogInvalidation
        )
    }()
    static let testValue = MCPToolCatalogClient.noop
    static let previewValue = MCPToolCatalogClient.noop
}

extension DependencyValues {
    var mcpToolCatalogClient: MCPToolCatalogClient {
        get { self[MCPToolCatalogClientKey.self] }
        set { self[MCPToolCatalogClientKey.self] = newValue }
    }
}
