import Foundation
import Logging

actor ClientToolExecutionBroker {
    typealias SendRequest = @Sendable (_ clientId: UUID, _ event: ToolExecuteRequestEvent) async throws -> Void
    typealias SendCancel = @Sendable (_ clientId: UUID, _ event: ToolExecuteCancelEvent) async throws -> Void

    private struct PendingExecution: Sendable {
        let clientId: UUID
        let continuation: AsyncStream<ToolExecutionOutcome>.Continuation
        let conversationID: UUID
        let responseID: UUID
        let expectedToolCallID: UUID
        let expectedToolName: String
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
    ) async -> ToolExecutionOutcome {
        let requestID = UUID()
        let streamPair = AsyncStream.makeStream(
            of: ToolExecutionOutcome.self,
            bufferingPolicy: .bufferingNewest(1)
        )
        pendingByRequestID[requestID] = PendingExecution(
            clientId: clientId,
            continuation: streamPair.continuation,
            conversationID: conversationID,
            responseID: responseID,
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

        return await withTaskCancellationHandler {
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
                    with: .failure(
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
                    await self.finishPending(requestID: requestID, with: .failure(appError))
                }
            }
            defer {
                sendTask.cancel()
                timeoutTask.cancel()
            }

            for await outcome in streamPair.stream {
                return outcome
            }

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
                with: .failure(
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
            return
        }

        guard pending.expectedToolCallID == event.tool_call_id,
              pending.expectedToolName == event.tool_name else {
            finishPending(
                requestID: event.request_id,
                with: .failure(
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

        finishPending(requestID: event.request_id, with: outcome)
    }

    func cancelPending(for clientId: UUID) {
        let pendingIDs = pendingByRequestID.compactMap { requestID, pending in
            pending.clientId == clientId ? requestID : nil
        }
        for requestID in pendingIDs {
            finishPending(
                requestID: requestID,
                with: .failure(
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
        }
    }

    func cancelPending(responseID: UUID) async {
        let requestIDs = Array(requestIDsByResponseID[responseID] ?? [])
        for requestID in requestIDs {
            await cancelPendingRequest(requestID: requestID, propagateRemoteCancel: true)
        }
    }

    @discardableResult
    private func finishPending(
        requestID: UUID,
        with outcome: ToolExecutionOutcome
    ) -> Bool {
        guard let pending = pendingByRequestID.removeValue(forKey: requestID) else {
            return false
        }
        requestIDsByResponseID[pending.responseID]?.remove(requestID)
        if requestIDsByResponseID[pending.responseID]?.isEmpty == true {
            requestIDsByResponseID[pending.responseID] = nil
        }
        pending.continuation.yield(outcome)
        pending.continuation.finish()
        return true
    }

    private func cancelPendingRequest(
        requestID: UUID,
        propagateRemoteCancel: Bool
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
        pending.continuation.finish()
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
        let fallbackError = AppError.from(
            NSError(
                domain: "RealtimeToolExecution",
                code: 0,
                userInfo: [NSLocalizedDescriptionKey: payload.message]
            ),
            context: .realtimeWebSocket
        )
        return payload.appError
            ?? AppError(
                code: fallbackError.code,
                context: fallbackError.context,
                details: AppErrorDetails(payload.details),
                underlying: fallbackError.underlying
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
        return AppError(
            code: mapped.code,
            context: mapped.context,
            details: AppErrorDetails([
                "client_id": clientId.uuidString,
                "tool_call_id": request.toolCallID.uuidString,
                "tool_name": request.toolName
            ]),
            underlying: mapped.underlying
        )
    }
}
