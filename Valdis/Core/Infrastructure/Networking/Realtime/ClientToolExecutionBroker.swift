import Foundation
import Logging

actor ClientToolExecutionBroker {
    typealias SendRequest = @Sendable (_ clientId: UUID, _ event: ToolExecuteRequestEvent) async throws -> Void
    typealias SendCancel = @Sendable (_ clientId: UUID, _ event: ToolExecuteCancelEvent) async throws -> Void

    private struct PendingExecution: Sendable {
        let clientId: UUID
        let continuation: AsyncStream<PendingSignal>.Continuation
        let conversationID: UUID
        let responseID: UUID
        let request: ToolExecutionRequest
        let expectedToolCallID: UUID
        let expectedToolName: String
    }

    private enum PendingSignal: Sendable {
        case outcome(ToolExecutionOutcome)
        case cancelled
    }

    private let sendRequest: SendRequest
    private let sendCancel: SendCancel
    private let transportTimeoutGrace: Duration
    private let logger: Logger
    private var pendingByRequestID: [UUID: PendingExecution] = [:]
    private var requestIDsByResponseID: [UUID: Set<UUID>] = [:]

    init(
        sendRequest: @escaping SendRequest,
        sendCancel: @escaping SendCancel = { _, _ in },
        transportTimeoutGrace: Duration = .seconds(1),
        logger: Logger = Logger(label: "Realtime.ClientToolExecutionBroker")
    ) {
        self.sendRequest = sendRequest
        self.sendCancel = sendCancel
        self.transportTimeoutGrace = transportTimeoutGrace
        self.logger = logger
    }

    func execute(
        clientId: UUID,
        conversationID: UUID,
        responseID: UUID,
        request: ToolExecutionRequest
    ) async throws -> ToolExecutionOutcome {
        let requestID = UUID()
        let streamPair = AsyncStream.makeStream(
            of: PendingSignal.self,
            bufferingPolicy: .bufferingNewest(1)
        )
        pendingByRequestID[requestID] = PendingExecution(
            clientId: clientId,
            continuation: streamPair.continuation,
            conversationID: conversationID,
            responseID: responseID,
            request: request,
            expectedToolCallID: request.toolCallID,
            expectedToolName: request.toolName
        )
        requestIDsByResponseID[responseID, default: []].insert(requestID)

        let event = ToolExecuteRequestEvent(
            request_id: requestID,
            conversation_id: conversationID,
            response_id: responseID,
            tool_call_id: request.toolCallID,
            tool_name: request.toolName,
            arguments: request.arguments,
            execution_policy: request.executionPolicy
        )
        let sendRequest = self.sendRequest

        return try await withTaskCancellationHandler {
            let timeoutTask = Task<Void, Never> { [weak self] in
                guard let self else { return }
                do {
                    try await Task.sleep(for: self.transportTimeout(for: request))
                } catch is CancellationError {
                    return
                } catch {
                    return
                }
                let didFinish = await self.finishPending(
                    requestID: requestID,
                    with: .outcome(
                        .failure(
                            AppError(
                                code: .inference(.toolExecutionTimedOut),
                                context: .realtimeWebSocket,
                            details: AppErrorDetails([
                                "client_id": clientId.uuidString,
                                "request_id": requestID.uuidString,
                                "tool_call_id": request.toolCallID.uuidString,
                                "tool_name": request.toolName,
                                "response_id": responseID.uuidString
                            ]),
                            underlying: nil
                        )
                        )
                    )
                )
                if didFinish {
                    await self.sendRemoteCancel(
                        requestID: requestID,
                        clientId: clientId,
                        conversationID: conversationID,
                        responseID: responseID,
                        toolCallID: request.toolCallID,
                        toolName: request.toolName
                    )
                }
            }
            let sendTask = Task<Void, Never> { [weak self] in
                do {
                    try await sendRequest(clientId, event)
                } catch is CancellationError {
                    return
                } catch {
                    guard let self else { return }
                    let appError = await self.appError(
                        for: error,
                        request: request,
                        clientId: clientId
                    )
                    await self.finishPending(requestID: requestID, with: .outcome(.failure(appError)))
                }
            }
            defer {
                sendTask.cancel()
                timeoutTask.cancel()
            }

            for await signal in streamPair.stream {
                switch signal {
                case let .outcome(outcome):
                    return outcome
                case .cancelled:
                    throw CancellationError()
                }
            }

            try Task.checkCancellation()

            return .failure(
                AppError(
                    code: .inference(.streamEndedEarly),
                    context: .realtimeWebSocket,
                    details: AppErrorDetails([
                        "client_id": clientId.uuidString,
                        "tool_call_id": request.toolCallID.uuidString,
                        "tool_name": request.toolName,
                        "response_id": responseID.uuidString
                    ]),
                    underlying: nil
                )
            )
        } onCancel: {
            Task { [weak self] in
                await self?.cancelPending(responseID: responseID)
            }
        }
    }

    private func transportTimeout(for request: ToolExecutionRequest) -> Duration {
        .seconds(max(request.executionPolicy.timeout_seconds, 0)) + transportTimeoutGrace
    }

    func handleResult(clientId: UUID, event: ToolExecuteResultEvent) {
        guard let pending = pendingByRequestID[event.request_id] else {
            logger.warning(
                "Ignoring unexpected tool execution result",
                metadata: [
                    "clientId": .string(clientId.uuidString),
                    "requestId": .string(event.request_id.uuidString),
                    "toolCallId": .string(event.tool_call_id.uuidString),
                    "toolName": .string(event.tool_name)
                ]
            )
            return
        }

        guard pending.clientId == clientId else {
            finishPending(
                requestID: event.request_id,
                with: .outcome(
                    .failure(
                    AppError(
                        code: .realtime(.socketNotConnected),
                        context: .realtimeWebSocket,
                        details: AppErrorDetails([
                            "expected_client_id": pending.clientId.uuidString,
                            "actual_client_id": clientId.uuidString,
                            "request_id": event.request_id.uuidString
                        ]),
                        underlying: nil
                    )
                    )
                )
            )
            return
        }

        guard pending.expectedToolCallID == event.tool_call_id,
              pending.expectedToolName == event.tool_name else {
            finishPending(
                requestID: event.request_id,
                with: .outcome(
                    .failure(
                    AppError(
                        code: .realtime(.protocolMismatch),
                        context: .realtimeWebSocket,
                        details: AppErrorDetails([
                            "request_id": event.request_id.uuidString,
                            "expected_tool_call_id": pending.expectedToolCallID.uuidString,
                            "actual_tool_call_id": event.tool_call_id.uuidString,
                            "expected_tool_name": pending.expectedToolName,
                            "actual_tool_name": event.tool_name
                        ]),
                        underlying: nil
                    )
                    )
                )
            )
            logger.warning(
                "Rejecting mismatched tool execution result",
                metadata: [
                    "clientId": .string(clientId.uuidString),
                    "requestId": .string(event.request_id.uuidString),
                    "expectedToolCallId": .string(pending.expectedToolCallID.uuidString),
                    "actualToolCallId": .string(event.tool_call_id.uuidString),
                    "expectedToolName": .string(pending.expectedToolName),
                    "actualToolName": .string(event.tool_name)
                ]
            )
            return
        }

        let outcome = outcome(
            from: event,
            expectedToolCallID: pending.expectedToolCallID,
            expectedToolName: pending.expectedToolName
        )

        finishPending(requestID: event.request_id, with: .outcome(outcome))
    }

    func cancelPending(for clientId: UUID) {
        let pendingIDs = pendingByRequestID.compactMap { requestID, pending in
            pending.clientId == clientId ? requestID : nil
        }
        for requestID in pendingIDs {
            finishPending(
                requestID: requestID,
                with: .outcome(
                    .failure(
                    AppError(
                        code: .realtime(.socketNotConnected),
                        context: .realtimeWebSocket,
                        details: AppErrorDetails([
                            "client_id": clientId.uuidString,
                            "request_id": requestID.uuidString
                        ]),
                        underlying: nil
                    )
                    )
                )
            )
        }
    }

    func cancelPending(responseID: UUID) async {
        let requestIDs = Array(requestIDsByResponseID[responseID] ?? [])
        for requestID in requestIDs {
            await finishPendingRequest(
                requestID: requestID,
                propagateRemoteCancel: true,
                signal: .cancelled
            )
        }
    }

    func skipPending(responseID: UUID) async {
        let requestIDs = Array(requestIDsByResponseID[responseID] ?? [])
        for requestID in requestIDs {
            guard let pending = pendingByRequestID[requestID] else {
                continue
            }
            await finishPendingRequest(
                requestID: requestID,
                propagateRemoteCancel: false,
                signal: .outcome(Self.neutralOutcome(for: pending.request))
            )
        }
    }

    func pendingClientIDs(responseID: UUID) -> [UUID] {
        let requestIDs = requestIDsByResponseID[responseID] ?? []
        let clientIDs = requestIDs.compactMap { requestID in
            pendingByRequestID[requestID]?.clientId
        }
        return Array(Set(clientIDs))
    }

    func cancelPending(requestID: UUID) {
        finishPending(requestID: requestID, with: .cancelled)
    }

    func cancelPending(clientId: UUID, requestID: UUID) {
        guard let pending = pendingByRequestID[requestID] else {
            return
        }

        guard pending.clientId == clientId else {
            logger.warning(
                "Ignoring tool execution cancel for mismatched client",
                metadata: [
                    "requestId": .string(requestID.uuidString),
                    "expectedClientId": .string(pending.clientId.uuidString),
                    "actualClientId": .string(clientId.uuidString)
                ]
            )
            return
        }

        finishPending(requestID: requestID, with: .cancelled)
    }

    @discardableResult
    private func finishPending(
        requestID: UUID,
        with signal: PendingSignal
    ) -> Bool {
        guard let pending = pendingByRequestID.removeValue(forKey: requestID) else {
            return false
        }
        requestIDsByResponseID[pending.responseID]?.remove(requestID)
        if requestIDsByResponseID[pending.responseID]?.isEmpty == true {
            requestIDsByResponseID[pending.responseID] = nil
        }
        pending.continuation.yield(signal)
        pending.continuation.finish()
        return true
    }

    private func finishPendingRequest(
        requestID: UUID,
        propagateRemoteCancel: Bool,
        signal: PendingSignal?
    ) async {
        guard let pending = pendingByRequestID.removeValue(forKey: requestID) else {
            return
        }
        requestIDsByResponseID[pending.responseID]?.remove(requestID)
        if requestIDsByResponseID[pending.responseID]?.isEmpty == true {
            requestIDsByResponseID[pending.responseID] = nil
        }
        if propagateRemoteCancel {
            await sendRemoteCancel(
                requestID: requestID,
                clientId: pending.clientId,
                conversationID: pending.conversationID,
                responseID: pending.responseID,
                toolCallID: pending.expectedToolCallID,
                toolName: pending.expectedToolName
            )
        }
        if let signal {
            pending.continuation.yield(signal)
        }
        pending.continuation.finish()
    }

    private static func neutralOutcome(for request: ToolExecutionRequest) -> ToolExecutionOutcome {
        if let tool = ClientToolRegistry.tool(named: request.toolName) {
            return .success(tool.neutralResult(request: request))
        }
        return .success(
            ToolExecutionResult(
                toolCallID: request.toolCallID,
                toolName: request.toolName,
                output: .object([:])
            )
        )
    }

    private func outcome(
        from event: ToolExecuteResultEvent,
        expectedToolCallID: UUID,
        expectedToolName: String
    ) -> ToolExecutionOutcome {
        let result = event.output.map {
            ToolExecutionResult(
                toolCallID: expectedToolCallID,
                toolName: expectedToolName,
                output: $0
            )
        }

        switch event.result_kind {
        case .success:
            guard let result else {
                return malformedOutcome(
                    requestID: event.request_id,
                    toolCallID: expectedToolCallID,
                    toolName: expectedToolName
                )
            }
            return .success(result)

        case .recoverable:
            guard let result, let payload = event.error else {
                return malformedOutcome(
                    requestID: event.request_id,
                    toolCallID: expectedToolCallID,
                    toolName: expectedToolName
                )
            }
            return .recoverable(
                result: result,
                appError: appError(from: payload)
            )

        case .failure:
            guard let payload = event.error else {
                return malformedOutcome(
                    requestID: event.request_id,
                    toolCallID: expectedToolCallID,
                    toolName: expectedToolName
                )
            }
            return .failure(appError(from: payload))
        }
    }

    private func malformedOutcome(
        requestID: UUID,
        toolCallID: UUID,
        toolName: String
    ) -> ToolExecutionOutcome {
        .failure(
            AppError(
                code: .inference(.streamEndedEarly),
                context: .realtimeWebSocket,
                details: AppErrorDetails([
                    "request_id": requestID.uuidString,
                    "tool_call_id": toolCallID.uuidString,
                    "tool_name": toolName
                ]),
                underlying: nil
            )
        )
    }

    private func appError(from payload: RealtimeErrorPayload) -> AppError {
        return payload.appError
            ?? AppError(
                code: .unknown,
                context: .realtimeWebSocket,
                details: AppErrorDetails(payload.details),
                underlying: AppErrorUnderlying(
                    domain: "RealtimeToolExecution",
                    code: 0,
                    description: payload.message
                )
            )
    }

    private func sendRemoteCancel(
        requestID: UUID,
        clientId: UUID,
        conversationID: UUID,
        responseID: UUID,
        toolCallID: UUID,
        toolName: String
    ) async {
        do {
            try await sendCancel(
                clientId,
                ToolExecuteCancelEvent(
                    request_id: requestID,
                    conversation_id: conversationID,
                    response_id: responseID,
                    tool_call_id: toolCallID,
                    tool_name: toolName
                )
            )
        } catch {
            logger.warning(
                "Failed to send tool execution cancel",
                metadata: [
                    "clientId": .string(clientId.uuidString),
                    "requestId": .string(requestID.uuidString),
                    "responseId": .string(responseID.uuidString),
                    "toolCallId": .string(toolCallID.uuidString),
                    "toolName": .string(toolName),
                    "error": .string(String(describing: error))
                ]
            )
        }
    }

    private func appError(
        for error: Error,
        request: ToolExecutionRequest,
        clientId: UUID
    ) -> AppError {
        let mapped = AppError.from(error, context: .realtimeWebSocket)
        var details = mapped.details?.entries ?? [:]
        details["client_id"] = clientId.uuidString
        details["tool_call_id"] = request.toolCallID.uuidString
        details["tool_name"] = request.toolName
        return AppError(
            code: mapped.code,
            context: mapped.context,
            details: AppErrorDetails(details),
            underlying: mapped.underlying
        )
    }
}
