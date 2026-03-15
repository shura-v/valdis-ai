import Foundation

enum ToolExecutionRuntimeSupport {
    static func executeWithTimeout(
        request: ToolExecutionRequest,
        operation: @escaping @Sendable () async throws -> ToolExecutionOutcome
    ) async throws -> ToolExecutionOutcome {
        try Task.checkCancellation()
        let timeoutSeconds = request.executionPolicy.timeout_seconds

        return try await withThrowingTaskGroup(of: ToolExecutionOutcome.self) { group in
            group.addTask {
                try await operation()
            }
            group.addTask {
                let clampedSeconds = max(timeoutSeconds, 0)
                if clampedSeconds > 0 {
                    try await Task.sleep(for: .seconds(clampedSeconds))
                }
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
