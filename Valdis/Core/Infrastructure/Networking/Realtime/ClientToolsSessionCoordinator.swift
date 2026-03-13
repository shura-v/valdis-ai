import Foundation
import Logging

actor ClientToolsSessionCoordinator {
    private let capabilitySessions: CapabilitySessionsClient
    private let defaults: DefaultsClient
    private let locationAuthorization: LocationAuthorizationClient
    private let toolExecutor: ToolExecutorClient
    private let logger: Logger
    private var observationTasks: [Task<Void, Never>] = []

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
    }

    private func observeSessionState() async {
        let states = capabilitySessions.observe(.llm)
        for await state in states {
            guard Task.isCancelled == false else { break }
            guard state.provider?.kind == .serverBacked, state.phase == .connected else { continue }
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

            try await capabilitySessions.withLlmSession { session, state in
                guard state.provider?.kind == .serverBacked, state.phase == .connected else { return }
                guard let transport = await session.transportConnection() else { return }

                let event = ClientToolsUpdatedEvent(
                    tools_enabled: useTools,
                    use_server_tools: useServerTools,
                    tools: tools
                )
                let envelope = try RealtimeEventEnvelope(event)
                let command = TransportCommand(
                    id: UUID(),
                    payload: .realtime(envelope)
                )
                try await transport.send(command)
                logger.info(
                    "client_tools_snapshot_sent",
                    metadata: [
                        "reason": .string(reason),
                        "toolCount": .stringConvertible(tools.count),
                        "enabledToolCount": .stringConvertible(tools.filter(\.enabled).count),
                        "toolsEnabled": .stringConvertible(useTools),
                        "useServerTools": .stringConvertible(useServerTools)
                    ]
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

        let outcome: ToolExecutionOutcome
        if request.advertised_tool_names.contains(request.tool_name) {
            outcome = await toolExecutor.execute(
                ToolExecutionRequest(
                    toolCallID: request.tool_call_id,
                    toolName: request.tool_name,
                    arguments: request.arguments
                )
            )
        } else {
            outcome = .failure(
                AppError(
                    code: .inference(.toolExecutionUnavailable),
                    context: .realtimeWebSocket,
                    details: AppErrorDetails([
                        "tool_name": request.tool_name,
                        "tool_call_id": request.tool_call_id.uuidString,
                        "reason": "not_advertised"
                    ]),
                    underlying: nil
                )
            )
        }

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
                output: result.output,
                error: nil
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
}
