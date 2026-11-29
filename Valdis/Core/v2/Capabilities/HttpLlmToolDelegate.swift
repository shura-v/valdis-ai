import AnyLanguageModel
import Foundation

actor HttpLlmToolDelegate: ToolExecutionDelegate {
    typealias Execute = @Sendable (ProviderToolCallPayload) async throws -> ToolExecutionOutcome

    private let names: Set<String>
    private let execute: Execute?
    // The SDK can return a successful String response after .stop.
    private(set) var stopReason: AppError?

    init(names: Set<String>, execute: Execute?) {
        self.names = names
        self.execute = execute
    }

    func toolCallDecision(for call: Transcript.ToolCall, in session: LanguageModelSession) async -> ToolExecutionDecision {
        do {
            try Task.checkCancellation()
            guard names.contains(call.toolName), let execute else {
                throw AppError(code: .inference(.toolExecutionUnavailable), details: .init(["tool_name": call.toolName]))
            }
            let arguments = try JSONValue(data: Data(call.arguments.jsonString.utf8))
            let outcome = try await execute(.init(id: call.id, toolName: call.toolName, arguments: arguments))
            try Task.checkCancellation()
            switch outcome {
            case let .success(result), let .recoverable(result, _):
                return .provideOutput([.text(.init(content: try ToolExecutionOutputEncoder.string(from: result.output)))])
            case let .failure(error): throw error
            }
        } catch {
            stopReason = AppError.from(error)
            return .stop
        }
    }
}
