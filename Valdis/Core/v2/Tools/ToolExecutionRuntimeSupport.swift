import Foundation
import Logging

enum ToolExecutionRuntimeSupport {
    private static let logger = Logger(label: "ToolExecutionRuntimeSupport")
    private static let skipPollInterval = Duration.milliseconds(50)

    static func executeWithTimeout(
        request: ToolExecutionRequest,
        shouldReturnNeutral: (@Sendable () async -> Bool)? = nil,
        neutralResult: (@Sendable () -> ToolExecutionResult)? = nil,
        operation: @escaping @Sendable () async throws -> ToolExecutionOutcome
    ) async throws -> ToolExecutionOutcome {
        try Task.checkCancellation()
        let timeoutSeconds = request.executionPolicy.timeout_seconds

        return try await withThrowingTaskGroup(of: ToolExecutionOutcome.self) { group in
            group.addTask {
                do {
                    return try await operation()
                } catch is CancellationError {
                    if let shouldReturnNeutral,
                       let neutralResult,
                       await shouldReturnNeutral() {
                        logger.info(
                            "Tool execution converted cancellation into neutral result after skip",
                            metadata: [
                                "toolCallId": .string(request.toolCallID.uuidString),
                                "toolName": .string(request.toolName)
                            ]
                        )
                        return .success(neutralResult())
                    }
                    throw CancellationError()
                }
            }
            group.addTask {
                let clampedSeconds = max(timeoutSeconds, 0)
                if clampedSeconds > 0 {
                    try await Task.sleep(for: .seconds(clampedSeconds))
                }
                logger.warning(
                    "Tool execution timed out",
                    metadata: [
                        "toolCallId": .string(request.toolCallID.uuidString),
                        "toolName": .string(request.toolName),
                        "timeoutSeconds": .stringConvertible(clampedSeconds)
                    ]
                )
                return .failure(
                    AppError(
                        code: .inference(.toolExecutionTimedOut),
                        context: nil,
                        details: AppErrorDetails([
                            "tool_call_id": request.toolCallID.uuidString,
                            "tool_name": request.toolName,
                            "timeout_seconds": String(clampedSeconds)
                        ]),
                        underlying: nil
                    )
                )
            }
            if let shouldReturnNeutral, let neutralResult {
                group.addTask {
                    while await shouldReturnNeutral() == false {
                        try Task.checkCancellation()
                        try await Task.sleep(for: skipPollInterval)
                    }
                    logger.info(
                        "Tool execution finished early with neutral result after skip",
                        metadata: [
                            "toolCallId": .string(request.toolCallID.uuidString),
                            "toolName": .string(request.toolName)
                        ]
                    )
                    return .success(neutralResult())
                }
            }

            let outcome = try await group.next() ?? .failure(
                AppError(
                    code: .inference(.toolExecutionUnavailable),
                    context: nil,
                    details: AppErrorDetails([
                        "tool_call_id": request.toolCallID.uuidString,
                        "tool_name": request.toolName
                    ]),
                    underlying: nil
                )
            )
            group.cancelAll()
            return outcome
        }
    }
}
