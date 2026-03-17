import Foundation

enum CurrentDateTimeTool: ClientTool {
    static let id = "current_date_time"
    static var name: String { LocalToolNames.currentDateTime }
    static let displayName = "Date and Time"
    static let description = "Returns the current local date and time."
    static let isDeviceOnly = true
    static let inputSchema: JSONValue = .object([
        "type": .string("object"),
        "properties": .object([:]),
        "additionalProperties": .bool(false)
    ])
    static let executionPolicy = ToolExecutionPolicyDTO(timeout_seconds: 5)
    static func systemInstruction(context _: ToolSystemInstructionContext) -> String? { nil }

    static func isAvailable(
        in _: ToolAvailabilityContext
    ) -> Bool {
        true
    }

    static func execute(
        request: ToolExecutionRequest,
        context: ToolExecutionContext
    ) async throws -> ToolExecutionOutcome {
        await execute(
            request: request,
            now: context.now,
            timeZone: context.timeZone()
        )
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
        } catch let appError as AppError {
            return .failure(appError)
        } catch {
            return .failure(AppError.from(error))
        }
    }

    static func neutralResult(request: ToolExecutionRequest) -> ToolExecutionResult {
        ToolExecutionResult(
            toolCallID: request.toolCallID,
            toolName: request.toolName,
            output: .string("")
        )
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
            throw invalidInput(
                toolCallID: toolCallID,
                reason: "Arguments must be a JSON object."
            )
        }

        guard object.isEmpty else {
            throw invalidInput(
                toolCallID: toolCallID,
                reason: "This tool does not accept arguments."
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
