import Foundation
import Logging

/// Executes one proposed call. The provider, not this policy, decides whether another round is needed.
struct ConversationToolExecution: Sendable {
    let executor: ToolExecutorClient
    let broker: ClientToolExecutionBroker?
    let tracker: ToolExecutionStatusTracker?
    private let logger = Logger(label: "Inference.ConversationToolExecution")

    func execute(_ call: InferenceToolCallEvent, request: InferenceRequest, runtimeStore: ConversationRuntimeStore, inferenceId: UUID, now: @Sendable () -> Date) async throws -> ToolExecutionOutcome {
        try Task.checkCancellation()
        let definition = request.tools.first { $0.enabled && $0.name == call.toolName }
        let clientTool = request.clientTools.first { $0.enabled && $0.name == call.toolName }
        let tool = ClientToolRegistry.tool(named: call.toolName)
        let input = ToolExecutionRequest(toolCallID: call.toolCallID, toolName: call.toolName, arguments: call.arguments, executionPolicy: definition?.execution_policy ?? clientTool?.execution_policy ?? .init())
        let neutral: @Sendable () -> ToolExecutionResult = {
            ClientToolRegistry.tool(named: input.toolName)?.neutralResult(request: input) ?? .init(toolCallID: call.toolCallID, toolName: call.toolName, output: .object([:]))
        }
        let shouldSkip: @Sendable () async -> Bool = {
            await runtimeStore.shouldSkipTools(conversationId: call.conversationID, inferenceId: inferenceId)
        }
        if await shouldSkip() { return .success(neutral()) }
        let displayName = definition?.display_name.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
            ?? clientTool?.display_name.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty ?? tool?.displayName ?? call.toolName
        await tracker?.start(requestID: call.toolCallID, conversationID: call.conversationID, toolName: call.toolName, displayName: displayName, startedAt: now())
        let outcome: ToolExecutionOutcome
        do {
            if !request.tools.isEmpty, let clientId = request.realtimeClientID, clientTool != nil {
                guard let broker else { throw AppError(code: .inference(.toolExecutionUnavailable)) }
                logger.info("Executing client tool", metadata: ["name": "\(call.toolName)", "responseId": "\(call.responseID)"])
                outcome = try await broker.execute(clientId: clientId, conversationID: call.conversationID, responseID: call.responseID, request: input)
            } else {
                outcome = try await ToolExecutionRuntimeSupport.executeWithTimeout(request: input, shouldReturnNeutral: shouldSkip, neutralResult: neutral) {
                    try await executor.execute(input)
                }
            }
        } catch is CancellationError {
            await tracker?.finish(requestID: call.toolCallID)
            throw CancellationError()
        } catch {
            outcome = .failure(AppError.from(error))
        }
        await tracker?.finish(requestID: call.toolCallID)
        try Task.checkCancellation()
        return tool?.normalize(outcome: outcome, request: input) ?? outcome
    }
}
