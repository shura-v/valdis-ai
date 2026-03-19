import Foundation
import Logging

actor ClientToolExecutionBroker {
    typealias SendRequest = @Sendable (_ clientId: UUID, _ event: ToolExecuteRequestEvent) async throws -> Void
    typealias SendAbort = @Sendable (_ clientId: UUID, _ event: ToolExecuteAbortEvent) async throws -> Void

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
    private let sendAbort: SendAbort
    private let transportTimeoutGrace: Duration
    private let logger: Logger
    private var pendingByRequestID: [UUID: PendingExecution] = [:]
    private var requestIDsByResponseID: [UUID: Set<UUID>] = [:]

    init(
        sendRequest: @escaping SendRequest,
        sendAbort: @escaping SendAbort = { _, _ in },
        transportTimeoutGrace: Duration = .seconds(1),
        logger: Logger = Logger(label: "Realtime.ClientToolExecutionBroker")
    ) {
        self.sendRequest = sendRequest
        self.sendAbort = sendAbort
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
                    await self.sendRemoteAbort(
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
        guard let pending = pending(for: clientId, requestID: event.request_id, toolCallID: event.tool_call_id, toolName: event.tool_name, allowFinishOnMismatch: true) else {
            return
        }

        let outcome = outcome(
            from: event,
            expectedToolCallID: pending.expectedToolCallID,
            expectedToolName: pending.expectedToolName
        )

        finishPending(requestID: event.request_id, with: .outcome(outcome))
    }

    func handleError(clientId: UUID, event: ToolExecuteErrorEvent) {
        guard pending(for: clientId, requestID: event.request_id, toolCallID: event.tool_call_id, toolName: event.tool_name, allowFinishOnMismatch: true) != nil else {
            return
        }

        guard let appError = typedToolEventError(
            from: event.error
        ) else {
            finishPending(
                requestID: event.request_id,
                with: .outcome(
                    malformedOutcome(
                        requestID: event.request_id,
                        toolCallID: event.tool_call_id,
                        toolName: event.tool_name
                    )
                )
            )
            return
        }

        finishPending(requestID: event.request_id, with: .outcome(.failure(appError)))
    }

    private func pending(
        for clientId: UUID,
        requestID: UUID,
        toolCallID: UUID,
        toolName: String,
        allowFinishOnMismatch: Bool
    ) -> PendingExecution? {
        guard let pending = pendingByRequestID[requestID] else {
            logger.warning(
                "Ignoring unexpected tool execution result",
                metadata: [
                    "clientId": .string(clientId.uuidString),
                    "requestId": .string(requestID.uuidString),
                    "toolCallId": .string(toolCallID.uuidString),
                    "toolName": .string(toolName)
                ]
            )
            return nil
        }

        guard pending.clientId == clientId else {
            if allowFinishOnMismatch {
                finishPending(
                    requestID: requestID,
                    with: .outcome(
                        .failure(
                            AppError(
                                code: .realtime(.socketNotConnected),
                                context: .realtimeWebSocket,
                                details: AppErrorDetails([
                                    "expected_client_id": pending.clientId.uuidString,
                                    "actual_client_id": clientId.uuidString,
                                    "request_id": requestID.uuidString
                                ]),
                                underlying: nil
                            )
                        )
                    )
                )
            }
            return nil
        }

        guard pending.expectedToolCallID == toolCallID,
              pending.expectedToolName == toolName else {
            if allowFinishOnMismatch {
                finishPending(
                    requestID: requestID,
                    with: .outcome(
                        .failure(
                            AppError(
                                code: .realtime(.protocolMismatch),
                                context: .realtimeWebSocket,
                                details: AppErrorDetails([
                                    "request_id": requestID.uuidString,
                                    "expected_tool_call_id": pending.expectedToolCallID.uuidString,
                                    "actual_tool_call_id": toolCallID.uuidString,
                                    "expected_tool_name": pending.expectedToolName,
                                    "actual_tool_name": toolName
                                ]),
                                underlying: nil
                            )
                        )
                    )
                )
            }
            logger.warning(
                "Rejecting mismatched tool execution result",
                metadata: [
                    "clientId": .string(clientId.uuidString),
                    "requestId": .string(requestID.uuidString),
                    "expectedToolCallId": .string(pending.expectedToolCallID.uuidString),
                    "actualToolCallId": .string(toolCallID.uuidString),
                    "expectedToolName": .string(pending.expectedToolName),
                    "actualToolName": .string(toolName)
                ]
            )
            return nil
        }
        return pending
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
                propagateRemoteAbort: true,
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
                propagateRemoteAbort: false,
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
        propagateRemoteAbort: Bool,
        signal: PendingSignal?
    ) async {
        guard let pending = pendingByRequestID.removeValue(forKey: requestID) else {
            return
        }
        requestIDsByResponseID[pending.responseID]?.remove(requestID)
        if requestIDsByResponseID[pending.responseID]?.isEmpty == true {
            requestIDsByResponseID[pending.responseID] = nil
        }
        if propagateRemoteAbort {
            await sendRemoteAbort(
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

        switch (event.recoverable, result, event.error) {
        case (false, .some(let result), nil):
            return .success(result)

        case (true, .some(let result), .some(let payload)):
            guard let appError = typedToolEventError(from: payload) else {
                return malformedOutcome(
                    requestID: event.request_id,
                    toolCallID: expectedToolCallID,
                    toolName: expectedToolName
                )
            }
            return .recoverable(
                result: result,
                appError: appError
            )

        default:
            return malformedOutcome(
                requestID: event.request_id,
                toolCallID: expectedToolCallID,
                toolName: expectedToolName
            )
        }
    }

    private func malformedOutcome(
        requestID: UUID,
        toolCallID: UUID,
        toolName: String
    ) -> ToolExecutionOutcome {
        .failure(malformedToolEventError(
            requestID: requestID,
            toolCallID: toolCallID,
            toolName: toolName
        ))
    }

    private func malformedToolEventError(
        requestID: UUID,
        toolCallID: UUID,
        toolName: String
    ) -> AppError {
        AppError(
            code: .realtime(.invalidPayload),
            context: .realtimeWebSocket,
            details: AppErrorDetails([
                "request_id": requestID.uuidString,
                "tool_call_id": toolCallID.uuidString,
                "tool_name": toolName
            ]),
            underlying: nil
        )
    }

    private func appError(from payload: RealtimeErrorPayload) -> AppError {
        AppError.from(realtimePayload: payload)
    }

    private func typedToolEventError(
        from payload: RealtimeErrorPayload
    ) -> AppError? {
        guard let stableCode = payload.details["app_error_code"],
              AppErrorCode(stableCode: stableCode) != nil else {
            return nil
        }
        return appError(from: payload)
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

    private func sendRemoteAbort(
        requestID: UUID,
        clientId: UUID,
        conversationID: UUID,
        responseID: UUID,
        toolCallID: UUID,
        toolName: String
    ) async {
        do {
            try await sendAbort(
                clientId,
                ToolExecuteAbortEvent(
                    request_id: requestID,
                    conversation_id: conversationID,
                    response_id: responseID,
                    tool_call_id: toolCallID,
                    tool_name: toolName
                )
            )
        } catch {
            logger.warning(
                "Failed to send tool execution abort",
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
}
