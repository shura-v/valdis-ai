import Foundation
import Logging

actor ClientToolsSessionCoordinator {
    private struct AdvertisedSnapshot: Sendable, Equatable {
        let toolsEnabled: Bool
        let useServerTools: Bool
        let tools: [ToolDefinitionDTO]

        var enabledToolNames: Set<String> {
            Set(
                tools
                    .filter(\.enabled)
                    .map(\.name)
            )
        }
    }

    private struct ActiveExecution: Sendable {
        let request: ToolExecuteRequestEvent
        let transport: any TransportConnection
        let task: Task<ToolExecutionOutcome, Error>
    }

    private let capabilitySessions: CapabilitySessionsClient
    private let defaults: DefaultsClient
    private let locationAuthorization: LocationAuthorizationClient
    private let toolExecutor: ToolExecutorClient
    private let logger: Logger
    private var observationTasks: [Task<Void, Never>] = []
    private var advertisedSnapshot: AdvertisedSnapshot?
    private var activeExecutionsByRequestID: [UUID: ActiveExecution] = [:]

    init(
        capabilitySessions: CapabilitySessionsClient,
        defaults: DefaultsClient,
        locationAuthorization: LocationAuthorizationClient = .live,
        toolExecutor: ToolExecutorClient = .live(),
        logger: Logger = Logger(label: "ClientToolsSessionCoordinator")
    ) {
        self.capabilitySessions = capabilitySessions
        self.defaults = defaults
        self.locationAuthorization = locationAuthorization
        self.toolExecutor = toolExecutor
        self.logger = logger
    }

    func start() {
        guard observationTasks.isEmpty else { return }
        observationTasks = [
            Task { await observeSessionState() },
            Task { await observeUseTools() },
            Task { await observeEnabledLocalTools() },
            Task { await observeUseServerTools() },
            Task { await observeLocationAuthorization() }
        ]
    }

    func stop() {
        let tasks = observationTasks
        observationTasks.removeAll()
        tasks.forEach { $0.cancel() }
        advertisedSnapshot = nil
        let activeExecutions = Array(activeExecutionsByRequestID.values)
        activeExecutionsByRequestID.removeAll()
        activeExecutions.forEach { $0.task.cancel() }
    }

    private func observeSessionState() async {
        let states = capabilitySessions.observe(.llm)
        for await state in states {
            guard Task.isCancelled == false else { break }
            guard state.provider?.kind == .serverBacked, state.phase == .connected else {
                advertisedSnapshot = nil
                continue
            }
            await sendCurrentSnapshot(reason: "session_connected")
        }
    }

    private func observeUseTools() async {
        let values = defaults.observeBool(.useTools)
        for await _ in values {
            guard Task.isCancelled == false else { break }
            await sendCurrentSnapshot(reason: "use_tools_changed")
        }
    }

    private func observeEnabledLocalTools() async {
        let values = defaults.observeStringArray(.enabledLocalTools)
        for await _ in values {
            guard Task.isCancelled == false else { break }
            await sendCurrentSnapshot(reason: "enabled_local_tools_changed")
        }
    }

    private func observeUseServerTools() async {
        let values = defaults.observeBool(.useServerTools)
        for await _ in values {
            guard Task.isCancelled == false else { break }
            await sendCurrentSnapshot(reason: "use_server_tools_changed")
        }
    }

    private func observeLocationAuthorization() async {
        let values = locationAuthorization.observe()
        for await _ in values {
            guard Task.isCancelled == false else { break }
            await sendCurrentSnapshot(reason: "location_authorization_changed")
        }
    }

    private func sendCurrentSnapshot(reason: String) async {
        guard let sessionState = await capabilitySessions.current(.llm),
              sessionState.provider?.kind == .serverBacked,
              sessionState.phase == .connected
        else {
            return
        }

        do {
            let snapshot = await currentSnapshot()
            let previousSnapshot = advertisedSnapshot
            let revokedToolNames = previousSnapshot?.enabledToolNames.subtracting(snapshot.enabledToolNames) ?? Set<String>()

            try await capabilitySessions.withLlmSession { session, state in
                guard state.provider?.kind == .serverBacked, state.phase == .connected else { return }
                guard let transport = await session.transportConnection() else { return }

                let event = ClientToolsUpdatedEvent(
                    tools_enabled: snapshot.toolsEnabled,
                    use_server_tools: snapshot.useServerTools,
                    tools: snapshot.tools
                )
                let envelope = try RealtimeEventEnvelope(event)
                let command = TransportCommand(
                    id: UUID(),
                    payload: .realtime(envelope)
                )
                try await transport.send(command)
            }
            advertisedSnapshot = snapshot
            logger.info(
                "client_tools_snapshot_sent",
                metadata: [
                    "reason": .string(reason),
                    "toolCount": .stringConvertible(snapshot.tools.count),
                    "enabledToolCount": .stringConvertible(snapshot.tools.filter(\.enabled).count),
                    "toolsEnabled": .stringConvertible(snapshot.toolsEnabled),
                    "useServerTools": .stringConvertible(snapshot.useServerTools)
                ]
            )
            if revokedToolNames.isEmpty == false {
                await cancelRevokedExecutions(
                    revokedToolNames,
                    reason: reason
                )
            }
        } catch {
            logger.warning(
                "client_tools_snapshot_send_failed",
                metadata: [
                    "reason": .string(reason),
                    "error": .string(String(describing: error))
                ]
            )
        }
    }

    func handleToolExecuteRequest(
        _ request: ToolExecuteRequestEvent,
        transport: any TransportConnection
    ) async {
        guard Task.isCancelled == false else { return }
        guard isAdvertised(toolName: request.tool_name) else {
            await cancelResponseCascade(
                for: request,
                transport: transport,
                reason: "tool_not_advertised"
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
            transport: transport,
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

        let resultEvent: ToolExecuteResultEvent
        switch outcome {
        case let .success(result):
            resultEvent = ToolExecuteResultEvent(
                request_id: request.request_id,
                conversation_id: request.conversation_id,
                response_id: request.response_id,
                tool_call_id: result.toolCallID,
                tool_name: result.toolName,
                result_kind: .success,
                output: result.output,
                error: nil
            )

        case let .recoverable(result, appError):
            var details = appError.details?.entries ?? [:]
            details["app_error_code"] = appError.code.stableCode
            if let context = appError.context {
                details["app_error_context"] = context.rawValue
            }
            resultEvent = ToolExecuteResultEvent(
                request_id: request.request_id,
                conversation_id: request.conversation_id,
                response_id: request.response_id,
                tool_call_id: result.toolCallID,
                tool_name: result.toolName,
                result_kind: .recoverable,
                output: result.output,
                error: RealtimeErrorPayload(
                    message: appError.userFacingMessage,
                    details: details
                )
            )

        case let .failure(appError):
            var details = appError.details?.entries ?? [:]
            details["app_error_code"] = appError.code.stableCode
            if let context = appError.context {
                details["app_error_context"] = context.rawValue
            }
            resultEvent = ToolExecuteResultEvent(
                request_id: request.request_id,
                conversation_id: request.conversation_id,
                response_id: request.response_id,
                tool_call_id: request.tool_call_id,
                tool_name: request.tool_name,
                result_kind: .failure,
                output: nil,
                error: RealtimeErrorPayload(
                    message: appError.userFacingMessage,
                    details: details
                )
            )
        }

        do {
            let envelope = try RealtimeEventEnvelope(resultEvent)
            try await transport.send(
                TransportCommand(
                    id: request.request_id,
                    payload: .realtime(envelope)
                )
            )
            logger.info(
                "client_tool_execution_result_sent",
                metadata: [
                    "requestId": .string(request.request_id.uuidString),
                    "toolCallId": .string(request.tool_call_id.uuidString),
                    "toolName": .string(request.tool_name)
                ]
            )
        } catch is CancellationError {
            return
        } catch {
            if Task.isCancelled {
                return
            }
            logger.warning(
                "client_tool_execution_result_send_failed",
                metadata: [
                    "requestId": .string(request.request_id.uuidString),
                    "toolCallId": .string(request.tool_call_id.uuidString),
                    "toolName": .string(request.tool_name),
                    "error": .string(String(describing: error))
                ]
            )
            await transport.shutdown()
        }
    }

    private func currentSnapshot() async -> AdvertisedSnapshot {
        let useTools = defaults.getBool(.useTools) ?? true
        let enabledLocalTools = defaults.getStringArray(.enabledLocalTools) ?? []
        let useServerTools = defaults.getBool(.useServerTools) ?? false
        let locationAuthorizationStatus = await locationAuthorization.current()
        let tools = useTools
            ? ToolDefinitionCatalog.snapshot(
                enabledToolIDs: enabledLocalTools,
                locationAuthorizationStatus: locationAuthorizationStatus
            )
            : []

        return AdvertisedSnapshot(
            toolsEnabled: useTools,
            useServerTools: useServerTools,
            tools: tools
        )
    }

    private func isAdvertised(toolName: String) -> Bool {
        advertisedSnapshot?.enabledToolNames.contains(toolName) == true
    }

    private func cancelRevokedExecutions(
        _ revokedToolNames: Set<String>,
        reason: String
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
                transport: execution.transport,
                reason: "tool_revoked_\(reason)"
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
        transport: any TransportConnection,
        reason: String
    ) async {
        do {
            let event = ConversationResponseCancelRequestEvent(
                conversation_id: request.conversation_id
            )
            let envelope = try RealtimeEventEnvelope(event)
            try await transport.send(
                TransportCommand(
                    id: UUID(),
                    payload: .realtime(envelope)
                )
            )
            logger.info(
                "client_tool_execution_cancel_dispatched",
                metadata: [
                    "reason": .string(reason),
                    "requestId": .string(request.request_id.uuidString),
                    "responseId": .string(request.response_id.uuidString),
                    "toolCallId": .string(request.tool_call_id.uuidString),
                    "toolName": .string(request.tool_name)
                ]
            )
        } catch is CancellationError {
            return
        } catch {
            if Task.isCancelled {
                return
            }
            logger.warning(
                "client_tool_execution_cancel_failed",
                metadata: [
                    "reason": .string(reason),
                    "requestId": .string(request.request_id.uuidString),
                    "responseId": .string(request.response_id.uuidString),
                    "toolCallId": .string(request.tool_call_id.uuidString),
                    "toolName": .string(request.tool_name),
                    "error": .string(String(describing: error))
                ]
            )
            await transport.shutdown()
        }
    }
}
