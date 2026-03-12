import Foundation

struct ToolExecutionRound: Equatable, Sendable {
    let leadingText: String?
    let toolCalls: [ProviderToolCallPayload]
    let toolResults: [ToolExecutionResult]

    init(
        leadingText: String?,
        toolCalls: [ProviderToolCallPayload],
        toolResults: [ToolExecutionResult]
    ) {
        self.leadingText = leadingText
        self.toolCalls = toolCalls
        self.toolResults = toolResults
    }
}
