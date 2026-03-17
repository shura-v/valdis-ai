import Foundation

struct ToolAvailabilityContext: Equatable, Sendable {
    let locationAuthorizationStatus: LocationAuthorizationStatus
}

struct ToolSystemInstructionContext: Equatable, Sendable {
    let systemLanguageIdentifier: String

    static var current: Self {
        Self(
            systemLanguageIdentifier: Locale.preferredLanguages.first ?? Locale.current.identifier
        )
    }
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
    static var isDeviceOnly: Bool { get }
    static var executionPolicy: ToolExecutionPolicyDTO { get }
    static func systemInstruction(context: ToolSystemInstructionContext) -> String?

    static func isAvailable(in context: ToolAvailabilityContext) -> Bool
    static func execute(
        request: ToolExecutionRequest,
        context: ToolExecutionContext
    ) async throws -> ToolExecutionOutcome
    static func neutralResult(request: ToolExecutionRequest) -> ToolExecutionResult
    static func classifyFailure(
        request: ToolExecutionRequest,
        appError: AppError
    ) -> ToolExecutionOutcome
}

extension ClientTool {
    static var isDeviceOnly: Bool { false }

    static func definition(enabled: Bool) -> ToolDefinitionDTO {
        definition(
            enabled: enabled,
            systemInstructionContext: .current
        )
    }

    static func definition(
        enabled: Bool,
        systemInstructionContext: ToolSystemInstructionContext
    ) -> ToolDefinitionDTO {
        ToolDefinitionDTO(
            id: id,
            name: name,
            display_name: displayName,
            description: description,
            input_schema: inputSchema,
            enabled: enabled,
            is_device_only: isDeviceOnly,
            execution_policy: executionPolicy,
            system_instruction: systemInstruction(context: systemInstructionContext)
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
