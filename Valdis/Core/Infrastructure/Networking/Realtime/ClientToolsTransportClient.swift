import Foundation

struct ClientToolExecutionTransportContext: Sendable {
    private let sendRealtimeCommand: @Sendable (_ id: UUID, _ envelope: RealtimeEventEnvelope) async throws -> Void
    private let shutdownTransport: @Sendable () async -> Void

    init(
        sendRealtimeCommand: @escaping @Sendable (_ id: UUID, _ envelope: RealtimeEventEnvelope) async throws -> Void,
        shutdownTransport: @escaping @Sendable () async -> Void
    ) {
        self.sendRealtimeCommand = sendRealtimeCommand
        self.shutdownTransport = shutdownTransport
    }

    func send(id: UUID, envelope: RealtimeEventEnvelope) async throws {
        try await sendRealtimeCommand(id, envelope)
    }

    func shutdown() async {
        await shutdownTransport()
    }
}

struct ClientToolsAdvertisedSnapshotPayload: Equatable, Sendable {
    let toolsEnabled: Bool
    let useServerTools: Bool
    let tools: [ToolDefinitionDTO]
}

struct ClientToolsTransportClient: Sendable {
    var executionContext: @Sendable (_ transport: any TransportConnection) -> ClientToolExecutionTransportContext
    var publishAdvertisedSnapshot: @Sendable (
        _ capabilitySessions: CapabilitySessionsClient,
        _ snapshot: ClientToolsAdvertisedSnapshotPayload
    ) async throws -> Void
    var sendExecutionResult: @Sendable (
        _ outcome: ToolExecutionOutcome,
        _ request: ToolExecuteRequestEvent,
        _ context: ClientToolExecutionTransportContext
    ) async throws -> Void
    var cancelExecution: @Sendable (
        _ request: ToolExecuteRequestEvent,
        _ context: ClientToolExecutionTransportContext
    ) async throws -> Void
}

extension ClientToolsTransportClient {
    static let live = Self(
        executionContext: { transport in
            ClientToolExecutionTransportContext(
                sendRealtimeCommand: { id, envelope in
                    try await transport.send(
                        TransportCommand(
                            id: id,
                            payload: .realtime(envelope)
                        )
                    )
                },
                shutdownTransport: {
                    await transport.shutdown()
                }
            )
        },
        publishAdvertisedSnapshot: { capabilitySessions, snapshot in
            try await capabilitySessions.withLlmSession { session, state in
                guard state.provider?.kind == .serverBacked, state.phase == .connected else { return }
                guard let transport = await session.transportConnection() else { return }

                let event = ClientToolsUpdatedEvent(
                    tools_enabled: snapshot.toolsEnabled,
                    use_server_tools: snapshot.useServerTools,
                    tools: snapshot.tools
                )
                let envelope = try RealtimeEventEnvelope(event)
                try await transport.send(
                    TransportCommand(
                        id: UUID(),
                        payload: .realtime(envelope)
                    )
                )
            }
        },
        sendExecutionResult: { outcome, request, context in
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
                if let contextValue = appError.context {
                    details["app_error_context"] = contextValue.rawValue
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
                if let contextValue = appError.context {
                    details["app_error_context"] = contextValue.rawValue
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

            let envelope = try RealtimeEventEnvelope(resultEvent)
            try await context.send(id: request.request_id, envelope: envelope)
        },
        cancelExecution: { request, context in
            let event = ToolExecuteCancelEvent(
                request_id: request.request_id,
                conversation_id: request.conversation_id,
                response_id: request.response_id,
                tool_call_id: request.tool_call_id,
                tool_name: request.tool_name
            )
            let envelope = try RealtimeEventEnvelope(event)
            try await context.send(id: request.request_id, envelope: envelope)
        }
    )
}
