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
            let execution = ConversationToolExecution(executor: toolExecutor, broker: clientToolExecutionBroker, tracker: toolExecutionStatusTracker)
            guard let outcome = try? await execution.execute(pendingToolCall, request: request, runtimeStore: runtimeStore, inferenceId: inferenceId, now: now) else { return nil }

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
