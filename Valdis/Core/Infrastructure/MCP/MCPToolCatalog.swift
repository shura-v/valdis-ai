import Foundation
import MCP

/// Which runtime owns MCP sources for this device. Local sources are active only for `.local`.
enum MCPRuntimeSelection: Hashable, Sendable {
    case local
    case server
}

/// Immutable view of the local runtime's MCP sources.
struct MCPToolCatalogSnapshot: Equatable, Sendable {
    var configFileURL: URL?
    var configError: AppError?
    var rows: [MCPToolSourceRow] = []
}

/// Owns MCP source rows for the local runtime, independent of Tools setup.
///
/// Every started inspection gets a fresh row-owned `inspectionID`; a result is applied only
/// while its row still carries that ID, so results from replaced or cancelled work are dropped.
actor MCPToolCatalog {
    private let configFileClient: MCPConfigFileClient
    private let sourceClient: MCPToolSourceClient
    private let defaults: DefaultsClient
    private let toolCatalogInvalidation: ClientToolCatalogInvalidationClient

    private var runtimeSelection: MCPRuntimeSelection?
    private var reloadGeneration = 0
    private var inspectionTasks: [String: Task<Void, Never>] = [:]
    private var observers: [UUID: AsyncStream<MCPToolCatalogSnapshot>.Continuation] = [:]
    private var snapshot = MCPToolCatalogSnapshot() {
        didSet {
            guard snapshot != oldValue else { return }
            observers.values.forEach { $0.yield(snapshot) }
            if snapshot.rows != oldValue.rows {
                let invalidation = toolCatalogInvalidation
                Task { await invalidation.invalidate() }
            }
        }
    }

    init(
        configFileClient: MCPConfigFileClient,
        sourceClient: MCPToolSourceClient,
        defaults: DefaultsClient,
        toolCatalogInvalidation: ClientToolCatalogInvalidationClient
    ) {
        self.configFileClient = configFileClient
        self.sourceClient = sourceClient
        self.defaults = defaults
        self.toolCatalogInvalidation = toolCatalogInvalidation
    }

    /// Emits the current snapshot immediately, then every change.
    func snapshots() -> AsyncStream<MCPToolCatalogSnapshot> {
        let id = UUID()
        let (stream, continuation) = AsyncStream.makeStream(of: MCPToolCatalogSnapshot.self)
        observers[id] = continuation
        continuation.onTermination = { _ in
            Task { await self.removeObserver(id) }
        }
        continuation.yield(snapshot)
        return stream
    }

    /// Tools offered to the model; local sources contribute nothing under a server runtime.
    func advertisedTools() -> [ToolDefinitionDTO] {
        runtimeSelection == .local ? snapshot.advertisedTools : []
    }

    func setRuntimeSelection(_ selection: MCPRuntimeSelection) async {
        guard runtimeSelection != selection else { return }
        runtimeSelection = selection

        switch selection {
        case .local:
            await reload()
        case .server:
            // Rows stay as they are: a runtime switch is not a source removal.
            reloadGeneration += 1
            cancelInspections()
        }
    }

    /// Rereads `mcp.json`, reconciles authorization, and inspects every enabled source.
    func reload() async {
        guard runtimeSelection == .local else { return }
        reloadGeneration += 1
        let generation = reloadGeneration
        snapshot.configError = nil
        cancelInspections()

        let configSnapshot: MCPConfigFileSnapshot
        do {
            configSnapshot = try await configFileClient.reload()
        } catch {
            guard generation == reloadGeneration else { return }
            cancelInspectionTasks()
            snapshot.configError = AppError.from(error)
            snapshot.rows = []
            return
        }
        guard generation == reloadGeneration else { return }

        let descriptors = Self.descriptors(from: configSnapshot)
        await sourceClient.reconcileAuthorization(descriptors)
        guard generation == reloadGeneration else { return }

        // Work started while the config was loading belongs to the previous rows.
        cancelInspectionTasks()
        let disabledServerNames = disabledServerNames()
        snapshot.configFileURL = configSnapshot.fileURL
        snapshot.rows = descriptors.map { descriptor in
            var row = MCPToolSourceRow(inspecting: descriptor)
            if disabledServerNames.contains(descriptor.serverName) {
                row.state = .disabled
            }
            return row
        }
        for row in snapshot.rows where row.state != .disabled {
            startInspection(for: row) { client, descriptor in
                try await client.inspect(descriptor)
            }
        }
    }

    /// Stores the enabled preference; enabling inspects the source again without touching authorization.
    func setEnabled(serverName: String, _ isEnabled: Bool) {
        var disabledServerNames = disabledServerNames()
        if isEnabled {
            disabledServerNames.remove(serverName)
        } else {
            disabledServerNames.insert(serverName)
        }
        defaults.setStringArray(
            disabledServerNames.isEmpty ? nil : disabledServerNames.sorted(),
            .mcpDisabledServers
        )

        guard runtimeSelection == .local,
              let index = rowIndex(serverName) else {
            return
        }
        let isDisabled = snapshot.rows[index].state == .disabled
        guard isEnabled == isDisabled else { return }

        if isEnabled {
            startInspection(for: replaceRow(at: index)) { client, descriptor in
                try await client.inspect(descriptor)
            }
        } else {
            inspectionTasks.removeValue(forKey: serverName)?.cancel()
            var row = MCPToolSourceRow(inspecting: snapshot.rows[index].descriptor)
            row.state = .disabled
            snapshot.rows[index] = row
        }
    }

    func signIn(serverName: String) {
        guard runtimeSelection == .local,
              let index = rowIndex(serverName),
              snapshot.rows[index].canSignIn else {
            return
        }
        startInspection(for: replaceRow(at: index)) { client, descriptor in
            try await client.signIn(descriptor)
        }
    }

    func signOut(serverName: String) {
        guard runtimeSelection == .local,
              let index = rowIndex(serverName),
              snapshot.rows[index].canSignOut else {
            return
        }
        startInspection(for: replaceRow(at: index)) { client, descriptor in
            await client.signOut(descriptor)
            try Task.checkCancellation()
            return try await client.inspect(descriptor)
        }
    }

    // MARK: - Calls

    /// Calls an advertised tool through its source. Returns `nil` when the name belongs to no
    /// MCP source, so the caller can report an unknown tool.
    func call(_ request: ToolExecutionRequest) async throws -> ToolExecutionOutcome? {
        let entry = runtimeSelection == .local
            ? snapshot.toolEntries.first(where: {
                $0.availability == .advertised && $0.advertisedName == request.toolName
            })
            : nil
        guard let entry, let row = snapshot.rows.first(where: { $0.serverName == entry.serverName }) else {
            // The source is disabled, not ready, or owned by the server runtime.
            guard let row = snapshot.rows.first(where: {
                request.toolName.hasPrefix("\($0.serverName)__")
            }) else {
                return nil
            }
            let toolName = String(request.toolName.dropFirst(row.serverName.count + 2))
            return .failure(
                Self.callError(.mcp(.toolUnavailable), serverName: row.serverName, toolName: toolName)
            )
        }

        let serverName = row.serverName
        let toolName = entry.tool.name
        guard case let .object(arguments) = request.arguments else {
            return .failure(
                Self.callError(.mcp(.toolArgumentsInvalid), serverName: serverName, toolName: toolName)
            )
        }

        let result: CallTool.Result
        do {
            result = try await sourceClient.call(
                row.descriptor,
                toolName,
                arguments.mapValues(Value.init(jsonValue:))
            )
        } catch {
            if Task.isCancelled || error is CancellationError {
                throw CancellationError()
            }
            let appError = AppError.from(error)
            if appError.code == .mcp(.authorizationRequired),
               let index = snapshot.rows.firstIndex(where: {
                   $0.serverName == serverName && $0.inspectionID == row.inspectionID
               }) {
                snapshot.rows[index].state = .notAuthorized
            }
            return .failure(Self.withCallDetails(appError, serverName: serverName, toolName: toolName))
        }

        let output = ToolExecutionResult(
            toolCallID: request.toolCallID,
            toolName: request.toolName,
            output: .string(MCPToolCallOutput.text(from: result.content))
        )
        guard result.isError != true else {
            return .recoverable(
                result: output,
                appError: Self.callError(
                    .mcp(.toolCallReturnedError),
                    serverName: serverName,
                    toolName: toolName
                )
            )
        }
        return .success(output)
    }

    private static func callError(
        _ code: AppErrorCode,
        serverName: String,
        toolName: String
    ) -> AppError {
        withCallDetails(AppError(code: code), serverName: serverName, toolName: toolName)
    }

    private static func withCallDetails(
        _ error: AppError,
        serverName: String,
        toolName: String
    ) -> AppError {
        var error = error
        var details = error.details?.entries ?? [:]
        details["server"] = serverName
        details["tool"] = toolName
        error.details = AppErrorDetails(details)
        return error
    }

    // MARK: - Inspection

    private func startInspection(
        for row: MCPToolSourceRow,
        operation: @escaping @Sendable (
            MCPToolSourceClient,
            MCPToolSourceDescriptor
        ) async throws -> MCPToolSourceInspection
    ) {
        let client = sourceClient
        let serverName = row.serverName
        let inspectionID = row.inspectionID
        let descriptor = row.descriptor
        inspectionTasks[serverName]?.cancel()
        inspectionTasks[serverName] = Task {
            let result: Result<MCPToolSourceInspection, AppError>
            do {
                result = .success(try await operation(client, descriptor))
            } catch {
                guard Task.isCancelled == false, (error is CancellationError) == false else {
                    return
                }
                result = .failure(AppError.from(error))
            }
            self.apply(result, serverName: serverName, inspectionID: inspectionID)
        }
    }

    private func apply(
        _ result: Result<MCPToolSourceInspection, AppError>,
        serverName: String,
        inspectionID: UUID
    ) {
        guard let index = snapshot.rows.firstIndex(where: {
            $0.serverName == serverName && $0.inspectionID == inspectionID
        }) else {
            return
        }
        inspectionTasks[serverName] = nil

        switch result {
        case let .success(.ready(tools, access)):
            snapshot.rows[index].state = .ready(tools: tools, access: access)
        case .success(.authorizationRequired):
            snapshot.rows[index].state = .notAuthorized
        case let .failure(error) where error.code == .mcp(.authorizationCancelled):
            snapshot.rows[index].state = .notAuthorized
        case let .failure(error):
            snapshot.rows[index].state = .failed(error)
        }
    }

    /// Cancels running work and retires the IDs of rows it would have updated.
    private func cancelInspections() {
        cancelInspectionTasks()
        snapshot.rows = snapshot.rows.map { row in
            var replacement = MCPToolSourceRow(inspecting: row.descriptor)
            replacement.state = row.state
            return replacement
        }
    }

    private func cancelInspectionTasks() {
        inspectionTasks.values.forEach { $0.cancel() }
        inspectionTasks = [:]
    }

    /// Starts a new inspection generation for one row; the previous result can no longer apply.
    private func replaceRow(at index: Int) -> MCPToolSourceRow {
        let row = MCPToolSourceRow(inspecting: snapshot.rows[index].descriptor)
        snapshot.rows[index] = row
        return row
    }

    private func rowIndex(_ serverName: String) -> Int? {
        snapshot.rows.firstIndex { $0.serverName == serverName }
    }

    private func disabledServerNames() -> Set<String> {
        Set(defaults.getStringArray(.mcpDisabledServers) ?? [])
    }

    private static func descriptors(
        from snapshot: MCPConfigFileSnapshot
    ) -> [MCPToolSourceDescriptor] {
        snapshot.config.servers
            .map { serverName, config in
                MCPToolSourceDescriptor(serverName: serverName, config: config)
            }
            .sorted { $0.serverName < $1.serverName }
    }

    private func removeObserver(_ id: UUID) {
        observers[id] = nil
    }
}
