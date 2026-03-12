import Foundation
import OpenAI

extension OpenAICompatibleLlmCapability {
    func toolResultMessage(
        for toolCall: ProviderToolCallPayload,
        result: ToolExecutionResult
    ) throws -> ChatQuery.ChatCompletionMessageParam {
        .tool(
            .init(
                content: .textContent(try ToolExecutionOutputEncoder.string(from: result.output)),
                toolCallId: toolCall.id
            )
        )
    }

    func makeChatQuery(
        kind: String,
        request: LlmInferenceRequest,
        supportSnapshot: LlmModelSupportSnapshot,
        messages: [ChatQuery.ChatCompletionMessageParam],
        maxOutputTokens: Int,
        temperature: Double
    ) -> ChatQuery {
        let tools: [ChatQuery.ChatCompletionToolParam]?
        if supportSnapshot.tools == .unsupported {
            tools = nil
        } else {
            tools = openAITools(from: request.tools)
        }
        var query = ChatQuery(
            messages: messages,
            model: request.modelID,
            maxCompletionTokens: maxOutputTokens,
            temperature: temperature,
            tools: tools
        )
        if kind != "openai" {
            query.maxTokens = maxOutputTokens
        }
        return query
    }

    func openAITools(from definitions: [ToolDefinitionDTO]) -> [ChatQuery.ChatCompletionToolParam]? {
        let tools = definitions
            .filter(\.enabled)
            .compactMap(openAITool(from:))
        return tools.isEmpty ? nil : tools
    }

    func openAITool(from definition: ToolDefinitionDTO) -> ChatQuery.ChatCompletionToolParam? {
        ChatQuery.ChatCompletionToolParam(
            function: .init(
                name: definition.name,
                description: definition.description,
                parameters: openAIJSONSchema(from: definition.input_schema)
            )
        )
    }

    func openAIJSONSchema(from value: JSONValue) -> JSONSchema? {
        guard let data = try? JSONEncoder().encode(value) else { return nil }
        return try? JSONDecoder().decode(JSONSchema.self, from: data)
    }
}
