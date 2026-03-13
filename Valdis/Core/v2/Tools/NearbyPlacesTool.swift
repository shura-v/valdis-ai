import Foundation

enum NearbyPlacesTool {
    static let name = "nearby_places"

    private enum ExecutionError: Error {
        case appError(AppError)
    }

    static func execute(
        request: ToolExecutionRequest
    ) async -> ToolExecutionOutcome {
        do {
            try validateArguments(request.arguments, toolCallID: request.toolCallID)
            return .success(
                ToolExecutionResult(
                    toolCallID: request.toolCallID,
                    toolName: request.toolName,
                    output: .string("New York, Central Park")
                )
            )
        } catch let ExecutionError.appError(appError) {
            return .failure(appError)
        } catch {
            return .failure(AppError.from(error))
        }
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

    private static func invalidInput(
        toolCallID: UUID,
        reason: String
    ) -> AppError {
        AppError(
            code: .inference(.toolExecutionInvalidInput),
            context: nil,
            details: AppErrorDetails([
                "tool_call_id": toolCallID.uuidString,
                "tool_name": name,
                "reason": reason
            ]),
            underlying: nil
        )
    }
}
