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
    private let executionStatusTracker: ToolExecutionStatusTracker?
    private var observationTask: Task<Void, Never>?
    private var advertisedSnapshot: ClientToolsAdvertisedSnapshot?
    private var activeExecutionsByRequestID: [UUID: ActiveExecution] = [:]

    init(
        capabilitySessions: CapabilitySessionsClient,
        advertisedSnapshotDriver: ClientToolsAdvertisedSnapshotDriver,
        transportClient: ClientToolsTransportClient = .live,
        toolExecutor: ToolExecutorClient = .live(),
        executionStatusTracker: ToolExecutionStatusTracker? = nil
    ) {
        self.capabilitySessions = capabilitySessions
        self.advertisedSnapshotDriver = advertisedSnapshotDriver
        self.transportClient = transportClient
        self.toolExecutor = toolExecutor
        self.executionStatusTracker = executionStatusTracker
    }

    init(
        capabilitySessions: CapabilitySessionsClient,
        defaults: DefaultsClient,
        locationAuthorization: LocationAuthorizationClient,
        secrets: SecretsClient = .live(),
        toolCatalogInvalidation: ClientToolCatalogInvalidationClient = .live,
        transportClient: ClientToolsTransportClient = .live,
        toolExecutor: ToolExecutorClient = .live(),
        executionStatusTracker: ToolExecutionStatusTracker? = nil
    ) {
        let toolCatalog = ClientToolCatalogClient.live(
            defaults: defaults,
            secrets: secrets,
            invalidation: toolCatalogInvalidation,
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
            toolExecutor: toolExecutor,
            executionStatusTracker: executionStatusTracker
        )
    }

    init(
        capabilitySessions: CapabilitySessionsClient,
        defaults: DefaultsClient,
        advertisedSnapshotDriver: ClientToolsAdvertisedSnapshotDriver? = nil,
        toolCatalog: ClientToolCatalogClient = .live(),
        transportClient: ClientToolsTransportClient = .live,
        toolExecutor: ToolExecutorClient = .live(),
        executionStatusTracker: ToolExecutionStatusTracker? = nil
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
            toolExecutor: toolExecutor,
            executionStatusTracker: executionStatusTracker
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
        let requestIDs = Array(activeExecutionsByRequestID.keys)
        activeExecutionsByRequestID.removeAll()
        activeExecutions.forEach { $0.task.cancel() }
        if let executionStatusTracker, requestIDs.isEmpty == false {
            Task {
                for requestID in requestIDs {
                    await executionStatusTracker.finish(requestID: requestID)
                }
            }
        }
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
            try await transportClient.publishAdvertisedSnapshot(
                capabilitySessions,
                ClientToolsAdvertisedSnapshotPayload(
                    toolsEnabled: snapshot.toolsEnabled,
                    useServerTools: snapshot.useServerTools,
                    tools: snapshot.tools
                )
            )
            advertisedSnapshot = snapshot
        } catch {}
    }

    func handleToolExecuteRequest(
        _ request: ToolExecuteRequestEvent,
        context: ClientToolExecutionTransportContext
    ) async {
        guard Task.isCancelled == false else { return }
        guard isAdvertised(toolName: request.tool_name) else {
            await cancelExecution(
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
        if let executionStatusTracker {
            await executionStatusTracker.start(
                requestID: request.request_id,
                conversationID: request.conversation_id,
                toolName: request.tool_name,
                displayName: displayName(for: request.tool_name)
            )
        }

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
            let removedExecution = activeExecutionsByRequestID.removeValue(forKey: request.request_id)
            if removedExecution != nil, let executionStatusTracker {
                await executionStatusTracker.finish(requestID: request.request_id)
            }
            return
        } catch {
            outcome = .failure(
                AppError.from(error, context: .realtimeWebSocket)
            )
        }

        let removedExecution = activeExecutionsByRequestID.removeValue(forKey: request.request_id)
        guard removedExecution != nil else { return }
        if let executionStatusTracker {
            await executionStatusTracker.finish(requestID: request.request_id)
        }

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

    func handleConversationToolsSkip(
        _ event: ConversationToolsSkipEvent
    ) {
        let matchingRequests: [UUID] = activeExecutionsByRequestID.compactMap {
            (entry: Dictionary<UUID, ActiveExecution>.Element) -> UUID? in
            let (requestID, execution) = entry
            guard execution.request.conversation_id == event.conversation_id else {
                return nil
            }
            if let responseID = event.response_id,
               execution.request.response_id != responseID {
                return nil
            }
            return requestID
        }

        for requestID in matchingRequests {
            guard let execution = activeExecutionsByRequestID.removeValue(forKey: requestID) else {
                continue
            }
            execution.task.cancel()
            if let executionStatusTracker {
                Task { await executionStatusTracker.finish(requestID: requestID) }
            }
        }
    }

    private func isAdvertised(toolName: String) -> Bool {
        advertisedSnapshot?.enabledToolNames.contains(toolName) == true
    }

    private func displayName(for toolName: String) -> String {
        advertisedSnapshot?
            .tools
            .first(where: { $0.name == toolName })?
            .display_name
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .nonEmpty
            ?? toolName
    }
    private func cancelExecution(
        for request: ToolExecuteRequestEvent,
        context: ClientToolExecutionTransportContext
    ) async {
        do {
            try await transportClient.sendExecutionResult(
                .failure(
                    AppError(
                        code: .inference(.toolExecutionUnavailable),
                        context: .realtimeWebSocket,
                        details: AppErrorDetails([
                            "request_id": request.request_id.uuidString,
                            "conversation_id": request.conversation_id.uuidString,
                            "response_id": request.response_id.uuidString,
                            "tool_call_id": request.tool_call_id.uuidString,
                            "tool_name": request.tool_name,
                            "reason": "tool_not_advertised"
                        ]),
                        underlying: nil
                    )
                ),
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
