import Foundation

enum CurrentDateTimeTool {
    static let name = "current_date_time"

    private enum ExecutionError: Error {
        case appError(AppError)
    }

    static func execute(
        request: ToolExecutionRequest,
        now: @escaping @Sendable () -> Date,
        timeZone: TimeZone = .current
    ) async -> ToolExecutionOutcome {
        do {
            try validateArguments(request.arguments, toolCallID: request.toolCallID)
            let output = makeOutput(now: now(), timeZone: timeZone)
            return .success(
                ToolExecutionResult(
                    toolCallID: request.toolCallID,
                    toolName: request.toolName,
                    output: output
                )
            )
        } catch let ExecutionError.appError(appError) {
            return .failure(appError)
        } catch {
            return .failure(AppError.from(error))
        }
    }

    static func classifyFailure(
        request _: ToolExecutionRequest,
        appError: AppError
    ) -> ToolExecutionOutcome {
        .failure(appError)
    }

    private static func validateArguments(
        _ arguments: JSONValue,
        toolCallID: UUID
    ) throws {
        guard case let .object(object) = arguments else {
            throw ExecutionError.appError(
                invalidInput(
                    toolCallID: toolCallID,
                    reason: "Arguments must be a JSON object."
                )
            )
        }

        guard object.isEmpty else {
            throw ExecutionError.appError(
                invalidInput(
                    toolCallID: toolCallID,
                    reason: "This tool does not accept arguments."
                )
            )
        }
    }

    private static func makeOutput(now: Date, timeZone: TimeZone) -> JSONValue {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return .string(formatter.string(from: now))
    }

    private static func invalidInput(
        toolCallID: UUID,
        reason: String
    ) -> AppError {
        let details: [String: String] = [
            "tool_call_id": toolCallID.uuidString,
            "tool_name": name,
            "reason": reason
        ]

        return AppError(
            code: .inference(.toolExecutionInvalidInput),
            context: nil,
            details: AppErrorDetails(details),
            underlying: nil
        )
    }
}
