import Foundation

actor ClientToolsSessionCoordinator {
    private struct ActiveExecution: Sendable {
        let request: ToolExecuteRequestEvent
        let context: ClientToolExecutionTransportContext
        let task: Task<ToolExecutionOutcome, Error>
    }

    private let capabilitySessions: CapabilitySessionsClient
    private let advertisedSnapshotDriver: ClientToolsAdvertisedSnapshotDriver
    private let transportClient: ClientToolsTransportClient
    private let toolExecutor: ToolExecutorClient
    private var observationTask: Task<Void, Never>?
    private var advertisedSnapshot: ClientToolsAdvertisedSnapshot?
    private var activeExecutionsByRequestID: [UUID: ActiveExecution] = [:]

    init(
        capabilitySessions: CapabilitySessionsClient,
        advertisedSnapshotDriver: ClientToolsAdvertisedSnapshotDriver,
        transportClient: ClientToolsTransportClient = .live,
        toolExecutor: ToolExecutorClient = .live()
    ) {
        self.capabilitySessions = capabilitySessions
        self.advertisedSnapshotDriver = advertisedSnapshotDriver
        self.transportClient = transportClient
        self.toolExecutor = toolExecutor
    }

    init(
        capabilitySessions: CapabilitySessionsClient,
        defaults: DefaultsClient,
        locationAuthorization: LocationAuthorizationClient,
        transportClient: ClientToolsTransportClient = .live,
        toolExecutor: ToolExecutorClient = .live()
    ) {
        let toolCatalog = ClientToolCatalogClient.live(
            locationAuthorization: locationAuthorization
        )
        self.init(
            capabilitySessions: capabilitySessions,
            advertisedSnapshotDriver: .live(
                capabilitySessions: capabilitySessions,
                defaults: defaults,
                toolCatalog: toolCatalog
            ),
            transportClient: transportClient,
            toolExecutor: toolExecutor
        )
    }

    init(
        capabilitySessions: CapabilitySessionsClient,
        defaults: DefaultsClient,
        advertisedSnapshotDriver: ClientToolsAdvertisedSnapshotDriver? = nil,
        toolCatalog: ClientToolCatalogClient = .live(),
        transportClient: ClientToolsTransportClient = .live,
        toolExecutor: ToolExecutorClient = .live()
    ) {
        self.init(
            capabilitySessions: capabilitySessions,
            advertisedSnapshotDriver: advertisedSnapshotDriver
                ?? .live(
                    capabilitySessions: capabilitySessions,
                    defaults: defaults,
                    toolCatalog: toolCatalog
                ),
            transportClient: transportClient,
            toolExecutor: toolExecutor
        )
    }

    func start() {
        guard observationTask == nil else { return }
        observationTask = Task { await observeAdvertisedSnapshots() }
    }

    func stop() {
        let task = observationTask
        observationTask = nil
        task?.cancel()
        advertisedSnapshot = nil
        let activeExecutions = Array(activeExecutionsByRequestID.values)
        activeExecutionsByRequestID.removeAll()
        activeExecutions.forEach { $0.task.cancel() }
    }

    private func observeAdvertisedSnapshots() async {
        let events = advertisedSnapshotDriver.events()
        for await event in events {
            guard Task.isCancelled == false else { break }
            switch event {
            case .clear:
                advertisedSnapshot = nil
            case let .snapshot(snapshot):
                await publishAdvertisedSnapshot(snapshot)
            }
        }
    }

    private func publishAdvertisedSnapshot(
        _ snapshot: ClientToolsAdvertisedSnapshot
    ) async {
        do {
            let previousSnapshot = advertisedSnapshot
            let revokedToolNames = previousSnapshot?.enabledToolNames.subtracting(snapshot.enabledToolNames) ?? Set<String>()
            try await transportClient.publishAdvertisedSnapshot(
                capabilitySessions,
                ClientToolsAdvertisedSnapshotPayload(
                    toolsEnabled: snapshot.toolsEnabled,
                    useServerTools: snapshot.useServerTools,
                    tools: snapshot.tools
                )
            )
            advertisedSnapshot = snapshot
            if revokedToolNames.isEmpty == false {
                await cancelRevokedExecutions(revokedToolNames)
            }
        } catch {}
    }

    func handleToolExecuteRequest(
        _ request: ToolExecuteRequestEvent,
        context: ClientToolExecutionTransportContext
    ) async {
        guard Task.isCancelled == false else { return }
        guard isAdvertised(toolName: request.tool_name) else {
            await cancelResponseCascade(
                for: request,
                context: context
            )
            return
        }

        let executionTask = Task<ToolExecutionOutcome, Error> {
            try await toolExecutor.execute(
                ToolExecutionRequest(
                    toolCallID: request.tool_call_id,
                    toolName: request.tool_name,
                    arguments: request.arguments,
                    executionPolicy: request.execution_policy
                )
            )
        }
        activeExecutionsByRequestID[request.request_id] = ActiveExecution(
            request: request,
            context: context,
            task: executionTask
        )

        let outcome: ToolExecutionOutcome
        do {
            outcome = try await withTaskCancellationHandler {
                do {
                    return try await executionTask.value
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    return .failure(
                        AppError.from(error, context: .realtimeWebSocket)
                    )
                }
            } onCancel: {
                executionTask.cancel()
            }
        } catch is CancellationError {
            _ = activeExecutionsByRequestID.removeValue(forKey: request.request_id)
            return
        } catch {
            outcome = .failure(
                AppError.from(error, context: .realtimeWebSocket)
            )
        }

        let removedExecution = activeExecutionsByRequestID.removeValue(forKey: request.request_id)
        guard removedExecution != nil else { return }

        guard Task.isCancelled == false else { return }

        do {
            try await transportClient.sendExecutionResult(
                outcome,
                request,
                context
            )
        } catch is CancellationError {
            return
        } catch {
            if Task.isCancelled {
                return
            }
            await context.shutdown()
        }
    }

    private func isAdvertised(toolName: String) -> Bool {
        advertisedSnapshot?.enabledToolNames.contains(toolName) == true
    }

    private func cancelRevokedExecutions(
        _ revokedToolNames: Set<String>
    ) async {
        guard revokedToolNames.isEmpty == false else { return }

        let revokedExecutions = activeExecutionsByRequestID.values.filter {
            revokedToolNames.contains($0.request.tool_name)
        }
        guard revokedExecutions.isEmpty == false else { return }

        for execution in revokedExecutions {
            activeExecutionsByRequestID.removeValue(forKey: execution.request.request_id)
            execution.task.cancel()
        }

        for execution in uniqueExecutionsByResponseID(revokedExecutions) {
            await cancelResponseCascade(
                for: execution.request,
                context: execution.context
            )
        }
    }

    private func uniqueExecutionsByResponseID(
        _ executions: [ActiveExecution]
    ) -> [ActiveExecution] {
        var uniqueByResponseID: [UUID: ActiveExecution] = [:]
        for execution in executions where uniqueByResponseID[execution.request.response_id] == nil {
            uniqueByResponseID[execution.request.response_id] = execution
        }
        return Array(uniqueByResponseID.values)
    }

    private func cancelResponseCascade(
        for request: ToolExecuteRequestEvent,
        context: ClientToolExecutionTransportContext
    ) async {
        do {
            try await transportClient.cancelResponseCascade(
                request,
                context
            )
        } catch is CancellationError {
            return
        } catch {
            if Task.isCancelled {
                return
            }
            await context.shutdown()
        }
    }
}
