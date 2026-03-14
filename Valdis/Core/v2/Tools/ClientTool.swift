import Foundation

struct ToolAvailabilityContext: Equatable, Sendable {
    let locationAuthorizationStatus: LocationAuthorizationStatus
}

struct ToolExecutionContext: Sendable {
    let now: @Sendable () -> Date
    let timeZone: @Sendable () -> TimeZone

    init(
        now: @escaping @Sendable () -> Date = Date.init,
        timeZone: @escaping @Sendable () -> TimeZone = { .current }
    ) {
        self.now = now
        self.timeZone = timeZone
    }
}

protocol ClientTool {
    static var id: String { get }
    static var name: String { get }
    static var displayName: String { get }
    static var description: String { get }
    static var inputSchema: JSONValue { get }
    static var executionPolicy: ToolExecutionPolicyDTO { get }
    static var systemInstruction: String? { get }

    static func isAvailable(in context: ToolAvailabilityContext) -> Bool
    static func execute(
        request: ToolExecutionRequest,
        context: ToolExecutionContext
    ) async throws -> ToolExecutionOutcome
    static func classifyFailure(
        request: ToolExecutionRequest,
        appError: AppError
    ) -> ToolExecutionOutcome
}

extension ClientTool {
    static func definition(enabled: Bool) -> ToolDefinitionDTO {
        ToolDefinitionDTO(
            id: id,
            name: name,
            display_name: displayName,
            description: description,
            input_schema: inputSchema,
            enabled: enabled,
            execution_policy: executionPolicy,
            system_instruction: systemInstruction
        )
    }

    static func normalize(
        outcome: ToolExecutionOutcome,
        request: ToolExecutionRequest
    ) -> ToolExecutionOutcome {
        switch outcome {
        case .success, .recoverable:
            outcome
        case let .failure(appError):
            classifyFailure(
                request: request,
                appError: appError
            )
        }
    }
}
