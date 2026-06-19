import Foundation
import Logging

extension InferenceRunner {
    static func makeToolLoopStream(
        runtimeStore: ConversationRuntimeStore,
        toolExecutor: ToolExecutorClient,
        clientToolExecutionBroker: ClientToolExecutionBroker?,
        toolExecutionStatusTracker: ToolExecutionStatusTracker?,
        logger: Logger,
        now: @escaping @Sendable () -> Date,
        request: InferenceRequest,
        conversationId: UUID,
        responseId: UUID,
        inferenceId: UUID,
        initialStep: @escaping @Sendable () async throws -> AsyncStream<InferenceEvent>,
        continueStep: @escaping @Sendable (
            _ rounds: [ToolExecutionRound]
        ) async throws -> AsyncStream<InferenceEvent>
    ) -> AsyncStream<InferenceEvent> {
        AsyncStream(bufferingPolicy: .unbounded) { continuation in
            let task = Task<Void, Never> {
                do {
                    var currentEvents = try await initialStep()
                    var rounds: [ToolExecutionRound] = []
                    var responseTextPrefix = ""

                    stepLoop: while Task.isCancelled == false {
                        var accumulatedText = ""
                        var pendingToolCalls: [InferenceToolCallEvent] = []

                        for await event in currentEvents {
                            try Task.checkCancellation()

                            switch event {
                            case let .textDelta(payload):
                                accumulatedText.append(payload.text)
                                responseTextPrefix.append(payload.text)
                                continuation.yield(.textDelta(payload))

                            case let .toolCall(payload):
                                if payload.phase == .started {
                                    pendingToolCalls.append(payload)
                                }
                                continuation.yield(.toolCall(payload))

                            case let .failed(payload):
                                guard Self.shouldContinueToolLoop(
                                    failedEvent: payload,
                                    pendingToolCalls: pendingToolCalls
                                ) else {
                                    continuation.yield(.failed(payload))
                                    continuation.finish()
                                    return
                                }

                                guard
                                    let execution = await executeToolCalls(
                                        pendingToolCalls,
                                        runtimeStore: runtimeStore,
                                        toolExecutor: toolExecutor,
                                        clientToolExecutionBroker: clientToolExecutionBroker,
                                        toolExecutionStatusTracker: toolExecutionStatusTracker,
                                        logger: logger,
                                        now: now,
                                        request: request,
                                        conversationId: conversationId,
                                        responseId: responseId,
                                        inferenceId: inferenceId,
                                        continuation: continuation
                                    )
                                else {
                                    throw CancellationError()
                                }

                                rounds.append(
                                    ToolExecutionRound(
                                        leadingText: accumulatedText.isEmpty ? nil : accumulatedText,
                                        toolCalls: execution.toolCalls,
                                        toolResults: execution.results
                                    )
                                )
                                currentEvents = try await continueStep(
                                    rounds
                                )
                                continue stepLoop

                            case let .completed(message, completion):
                                continuation.yield(
                                    .completed(
                                        message: mergedCompletedMessage(
                                            message,
                                            responseTextPrefix: responseTextPrefix
                                        ),
                                        completion: completion
                                    )
                                )
                                continuation.finish()
                                return

                            case let .cancelled(payload):
                                continuation.yield(.cancelled(payload))
                                continuation.finish()
                                return
                            }
                        }

                        try Task.checkCancellation()
                        continuation.finish()
                        return
                    }
                } catch is CancellationError {
                    continuation.yield(
                        .cancelled(
                            ConversationResponseCancelledEvent(
                                conversationID: conversationId,
                                responseID: responseId,
                                updatedAt: now()
                            )
                        )
                    )
                    continuation.finish()
                } catch {
                    continuation.yield(
                        .failed(
                            Self.failurePayload(
                                now: now,
                                conversationId: conversationId,
                                responseId: responseId,
                                error: error
                            )
                        )
                    )
                    continuation.finish()
                }
            }

            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }

    private static func shouldContinueToolLoop(
        failedEvent: ConversationResponseFailedEvent,
        pendingToolCalls: [InferenceToolCallEvent]
    ) -> Bool {
        pendingToolCalls.isEmpty == false
            && failedEvent.error.details["app_error_code"] == AppErrorCode.inference(.toolLoopRequired).stableCode
    }

    private static func executeToolCalls(
        _ pendingToolCalls: [InferenceToolCallEvent],
        runtimeStore: ConversationRuntimeStore,
        toolExecutor: ToolExecutorClient,
        clientToolExecutionBroker: ClientToolExecutionBroker?,
        toolExecutionStatusTracker: ToolExecutionStatusTracker?,
        logger: Logger,
        now: @escaping @Sendable () -> Date,
        request: InferenceRequest,
        conversationId: UUID,
        responseId: UUID,
        inferenceId: UUID,
        continuation: AsyncStream<InferenceEvent>.Continuation
    ) async -> (toolCalls: [ProviderToolCallPayload], results: [ToolExecutionResult])? {
        var providerToolCalls: [ProviderToolCallPayload] = []
        var results: [ToolExecutionResult] = []

        for pendingToolCall in pendingToolCalls {
            let providerToolCall = ProviderToolCallPayload(
                id: pendingToolCall.providerToolCallID.isEmpty
                    ? pendingToolCall.toolCallID.uuidString
                    : pendingToolCall.providerToolCallID,
                toolName: pendingToolCall.toolName,
                arguments: pendingToolCall.arguments
            )
            let executionPolicy = toolExecutionPolicy(
                for: pendingToolCall.toolName,
                request: request
            )

            let executionRequest = ToolExecutionRequest(
                toolCallID: pendingToolCall.toolCallID,
                toolName: pendingToolCall.toolName,
                arguments: pendingToolCall.arguments,
                executionPolicy: executionPolicy
            )
            if await runtimeStore.shouldSkipTools(
                conversationId: conversationId,
                inferenceId: inferenceId
            ) {
                let neutralResult = neutralToolResult(for: executionRequest)
                providerToolCalls.append(providerToolCall)
                results.append(neutralResult)
                continuation.yield(
                    .toolCall(
                        InferenceToolCallEvent(
                            conversationID: pendingToolCall.conversationID,
                            responseID: pendingToolCall.responseID,
                            toolCallID: pendingToolCall.toolCallID,
                            providerToolCallID: pendingToolCall.providerToolCallID,
                            toolName: pendingToolCall.toolName,
                            arguments: pendingToolCall.arguments,
                            phase: .completed,
                            updatedAt: now()
                        )
                    )
                )
                continue
            }
            let rawOutcome: ToolExecutionOutcome
            let hostToolNames = request.tools.filter(\.enabled).map(\.name).joined(separator: ",")
            let clientToolNames = request.clientTools.filter(\.enabled).map(\.name).joined(separator: ",")
            let registryToolKnown = ClientToolRegistry.tool(named: pendingToolCall.toolName) != nil
            let shouldExecuteRemotely = request.tools.isEmpty == false
                && request.realtimeClientID != nil
                && request.clientTools.contains { $0.enabled && $0.name == pendingToolCall.toolName }
                && clientToolExecutionBroker != nil
            logger.info(
                "Executing tool call",
                metadata: [
                    "conversationId": .string(conversationId.uuidString),
                    "responseId": .string(responseId.uuidString),
                    "toolCallId": .string(pendingToolCall.toolCallID.uuidString),
                    "providerToolCallId": .string(pendingToolCall.providerToolCallID),
                    "toolName": .string(pendingToolCall.toolName),
                    "executionRoute": .string(shouldExecuteRemotely ? "remote_client" : "local_executor"),
                    "registryToolKnown": .string(registryToolKnown ? "true" : "false"),
                    "hostToolNames": .string(hostToolNames),
                    "clientToolNames": .string(clientToolNames),
                    "hasRealtimeClientId": .string(request.realtimeClientID == nil ? "false" : "true")
                ]
            )
            if let toolExecutionStatusTracker {
                await toolExecutionStatusTracker.start(
                    requestID: pendingToolCall.toolCallID,
                    conversationID: conversationId,
                    toolName: pendingToolCall.toolName,
                    displayName: toolDisplayName(
                        for: pendingToolCall.toolName,
                        request: request
                    ),
                    startedAt: now()
                )
            }

            if shouldExecuteRemotely,
               let clientId = request.realtimeClientID,
               let clientToolExecutionBroker {
                do {
                    rawOutcome = try await clientToolExecutionBroker.execute(
                        clientId: clientId,
                        conversationID: conversationId,
                        responseID: responseId,
                        request: executionRequest
                    )
                } catch is CancellationError {
                    if let toolExecutionStatusTracker {
                        await toolExecutionStatusTracker.finish(requestID: pendingToolCall.toolCallID)
                    }
                    return nil
                } catch {
                    rawOutcome = .failure(AppError.from(error))
                }
            } else {
                do {
                    rawOutcome = try await ToolExecutionRuntimeSupport.executeWithTimeout(
                        request: executionRequest,
                        shouldReturnNeutral: {
                            await runtimeStore.shouldSkipTools(
                                conversationId: conversationId,
                                inferenceId: inferenceId
                            )
                        },
                        neutralResult: {
                            neutralToolResult(for: executionRequest)
                        }
                    ) {
                        try await toolExecutor.execute(executionRequest)
                    }
                } catch is CancellationError {
                    if let toolExecutionStatusTracker {
                        await toolExecutionStatusTracker.finish(requestID: pendingToolCall.toolCallID)
                    }
                    return nil
                } catch {
                    rawOutcome = .failure(AppError.from(error))
                }
            }
            if let toolExecutionStatusTracker {
                await toolExecutionStatusTracker.finish(requestID: pendingToolCall.toolCallID)
            }

            let outcome = if let tool = ClientToolRegistry.tool(named: executionRequest.toolName) {
                tool.normalize(
                    outcome: rawOutcome,
                    request: executionRequest
                )
            } else {
                rawOutcome
            }

            if Task.isCancelled {
                return nil
            }

            switch outcome {
            case let .success(result):
                logger.info(
                    "Tool call completed",
                    metadata: [
                        "conversationId": .string(conversationId.uuidString),
                        "responseId": .string(responseId.uuidString),
                        "toolCallId": .string(pendingToolCall.toolCallID.uuidString),
                        "providerToolCallId": .string(pendingToolCall.providerToolCallID),
                        "toolName": .string(pendingToolCall.toolName)
                    ]
                )
                providerToolCalls.append(providerToolCall)
                results.append(result)
                continuation.yield(
                    .toolCall(
                        InferenceToolCallEvent(
                            conversationID: pendingToolCall.conversationID,
                            responseID: pendingToolCall.responseID,
                            toolCallID: pendingToolCall.toolCallID,
                            providerToolCallID: pendingToolCall.providerToolCallID,
                            toolName: pendingToolCall.toolName,
                            arguments: pendingToolCall.arguments,
                            phase: .completed,
                            updatedAt: now()
                        )
                    )
                )

            case let .recoverable(result, appError):
                logger.warning(
                    "Tool call returned recoverable error",
                    metadata: [
                        "conversationId": .string(conversationId.uuidString),
                        "responseId": .string(responseId.uuidString),
                        "toolCallId": .string(pendingToolCall.toolCallID.uuidString),
                        "providerToolCallId": .string(pendingToolCall.providerToolCallID),
                        "toolName": .string(pendingToolCall.toolName),
                        "appErrorCode": .string(appError.code.stableCode)
                    ]
                )
                providerToolCalls.append(providerToolCall)
                results.append(result)
                continuation.yield(
                    .toolCall(
                        InferenceToolCallEvent(
                            conversationID: pendingToolCall.conversationID,
                            responseID: pendingToolCall.responseID,
                            toolCallID: pendingToolCall.toolCallID,
                            providerToolCallID: pendingToolCall.providerToolCallID,
                            toolName: pendingToolCall.toolName,
                            arguments: pendingToolCall.arguments,
                            phase: .failed,
                            detail: appError.userFacingMessage,
                            updatedAt: now()
                        )
                    )
                )
                continue

            case let .failure(appError):
                logger.error(
                    "Tool call failed",
                    metadata: [
                        "conversationId": .string(conversationId.uuidString),
                        "responseId": .string(responseId.uuidString),
                        "toolCallId": .string(pendingToolCall.toolCallID.uuidString),
                        "providerToolCallId": .string(pendingToolCall.providerToolCallID),
                        "toolName": .string(pendingToolCall.toolName),
                        "appErrorCode": .string(appError.code.stableCode),
                        "appErrorDetails": .string(appError.details?.entries.description ?? "")
                    ]
                )
                providerToolCalls.append(providerToolCall)
                continuation.yield(
                    .toolCall(
                        InferenceToolCallEvent(
                            conversationID: pendingToolCall.conversationID,
                            responseID: pendingToolCall.responseID,
                            toolCallID: pendingToolCall.toolCallID,
                            providerToolCallID: pendingToolCall.providerToolCallID,
                            toolName: pendingToolCall.toolName,
                            arguments: pendingToolCall.arguments,
                            phase: .failed,
                            detail: appError.userFacingMessage,
                            updatedAt: now()
                        )
                    )
                )
                continuation.yield(
                    .failed(
                        Self.failurePayload(
                            now: now,
                            conversationId: conversationId,
                            responseId: responseId,
                            appError: appError
                        )
                    )
                )
                return nil
            }
        }

        return (providerToolCalls, results)
    }

    private static func neutralToolResult(
        for request: ToolExecutionRequest
    ) -> ToolExecutionResult {
        if let tool = ClientToolRegistry.tool(named: request.toolName) {
            return tool.neutralResult(request: request)
        }
        return ToolExecutionResult(
            toolCallID: request.toolCallID,
            toolName: request.toolName,
            output: .object([:])
        )
    }

    private static func toolExecutionPolicy(
        for toolName: String,
        request: InferenceRequest
    ) -> ToolExecutionPolicyDTO {
        request.tools
            .first(where: { $0.enabled && $0.name == toolName })?
            .execution_policy
        ?? request.clientTools
            .first(where: { $0.enabled && $0.name == toolName })?
            .execution_policy
        ?? .init()
    }

    private static func toolDisplayName(
        for toolName: String,
        request: InferenceRequest
    ) -> String {
        request.tools
            .first(where: { $0.enabled && $0.name == toolName })?
            .display_name
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .nonEmpty
        ?? request.clientTools
            .first(where: { $0.enabled && $0.name == toolName })?
            .display_name
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .nonEmpty
        ?? ClientToolRegistry.tool(named: toolName)?.displayName
        ?? toolName
    }

    private static func mergedCompletedMessage(
        _ message: ConversationItemAddedEvent,
        responseTextPrefix: String
    ) -> ConversationItemAddedEvent {
        guard responseTextPrefix.isEmpty == false else {
            return message
        }

        let mergedText: String
        if message.text.hasPrefix(responseTextPrefix) {
            mergedText = message.text
        } else {
            mergedText = responseTextPrefix + message.text
        }

        guard mergedText != message.text else {
            return message
        }

        return ConversationItemAddedEvent(
            conversationID: message.conversationID,
            messageID: message.messageID,
            seq: message.seq,
            role: message.role,
            kind: message.kind,
            text: mergedText,
            attachmentIDs: message.message.attachment_ids,
            createdAt: message.createdAt,
            updatedAt: message.updatedAt,
            isDeleted: message.isDeleted
        )
    }

    private static func failurePayload(
        now: @escaping @Sendable () -> Date,
        conversationId: UUID,
        responseId: UUID,
        error: Error
    ) -> ConversationResponseFailedEvent {
        let appError = inferenceAppError(from: error)
        return ConversationResponseFailedEvent(
            conversationID: conversationId,
            responseID: responseId,
            error: RealtimeErrorPayload(
                message: appError.userFacingMessage,
                details: inferenceErrorDetails(from: error, appError: appError)
            ),
            updatedAt: now()
        )
    }

    private static func failurePayload(
        now: @escaping @Sendable () -> Date,
        conversationId: UUID,
        responseId: UUID,
        appError: AppError
    ) -> ConversationResponseFailedEvent {
        ConversationResponseFailedEvent(
            conversationID: conversationId,
            responseID: responseId,
            error: RealtimeErrorPayload(
                message: appError.userFacingMessage,
                details: inferenceErrorDetails(from: appError)
            ),
            updatedAt: now()
        )
    }

    private static func inferenceAppError(from error: Error) -> AppError {
        return AppError.from(error)
    }

    private static func inferenceErrorDetails(
        from error: Error,
        appError: AppError
    ) -> [String: String] {
        inferenceErrorDetails(from: appError)
    }

    private static func inferenceErrorDetails(from appError: AppError) -> [String: String] {
        var details: [String: String] = [
            "app_error_code": appError.code.stableCode
        ]

        if let context = appError.context {
            details["app_error_context"] = context.rawValue
        }
        if let appErrorDetails = appError.details {
            for entry in appErrorDetails.entries {
                details[entry.key] = entry.value
            }
        }
        if let underlying = appError.underlying {
            details["underlying_domain"] = underlying.domain
            details["underlying_code"] = String(underlying.code)
            let description = underlying.description.trimmingCharacters(in: .whitespacesAndNewlines)
            if description.isEmpty == false {
                details["underlying_description"] = description
            }
        }

        return details
    }
}
