import Foundation
import OpenAI

extension OpenAICompatibleLlmCapability {
    func makeChatQuery(
        kind: String,
        request: LlmInferenceRequest,
        supportSnapshot: LlmModelSupportSnapshot,
        messages: [ChatQuery.ChatCompletionMessageParam],
        maxOutputTokens: Int,
        temperature: Double
    ) -> ChatQuery {
        var query = ChatQuery(
            messages: messages,
            model: request.modelID,
            maxCompletionTokens: maxOutputTokens,
            temperature: temperature,
            tools: nil
        )
        if kind != "openai" {
            query.maxTokens = maxOutputTokens
        }
        return query
    }
}
