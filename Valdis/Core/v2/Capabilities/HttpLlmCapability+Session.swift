import AnyLanguageModel
import Foundation

extension HttpLlmCapability: SummarizingLlmCapability {
    nonisolated var modelProvisioning: ModelProvisioning? { nil }
    nonisolated var conversationsFacet: LlmConversationsFacet? { nil }

    func cancelResponse(_ cancellation: LlmResponseCancellation) async throws {
        await runtimeStore.cancelInference(conversationId: cancellation.conversationID, responseID: cancellation.responseID)
    }

    func summarize(request: LlmInferenceRequest, promptEnvelope: PromptEnvelope) async throws -> String {
        try await respond(modelID: request.modelID, to: promptEnvelope, params: request.params)
    }

    func createResponseEvents(_ request: LlmInferenceRequest) async throws -> AsyncStream<InferenceEvent> {
        let event = try await complete(request, executeTool: nil)
        return AsyncStream { continuation in
            continuation.yield(event)
            continuation.finish()
        }
    }

    func complete(_ request: LlmInferenceRequest, executeTool: HttpLlmToolDelegate.Execute?) async throws -> InferenceEvent {
        guard let envelope = request.promptEnvelope else {
            throw AppError(
                code: .inference(.invalidRequest),
                details: .init(["source": "HttpLlmCapability.complete", "reason": "Missing promptEnvelope"])
            )
        }
        let tools = try request.tools.filter(\.enabled).map { try CatalogTool($0) }
        let text = try await respond(modelID: request.modelID, to: envelope, tools: tools, executeTool: executeTool, params: request.params)
        let now = Date()
        return .completed(message: .init(conversationID: request.conversationID, messageID: UUID(), seq: MessageTimelineSequence.assistant.rawValue, role: .assistant, text: text, createdAt: now, updatedAt: now, isDeleted: false), completion: .init(conversationID: request.conversationID, responseID: request.responseID, updatedAt: now))
    }
}

private struct CatalogTool: Tool {
    let name: String
    let description: String
    let parameters: GenerationSchema

    init(_ definition: ToolDefinitionDTO) throws {
        name = definition.name
        description = definition.description
        do {
            parameters = try JSONDecoder().decode(GenerationSchema.self, from: definition.input_schema.encodedData())
        } catch {
            let diagnostic = AppError.from(error)
            throw AppError(
                code: .inference(.invalidRequest),
                details: .init(["source": "HttpLlmCapability.CatalogTool", "tool_name": definition.name, "field": "input_schema"]),
                underlying: diagnostic.underlying
            )
        }
    }

    func call(arguments: GeneratedContent) async throws -> String {
        // The delegate supplies actual Valdis results, including recoverable tool errors.
        throw AppError(code: .inference(.toolExecutionUnavailable), details: .init(["tool_name": name]))
    }
}
