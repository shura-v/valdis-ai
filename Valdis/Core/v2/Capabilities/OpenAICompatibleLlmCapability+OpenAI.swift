import OpenAI

extension OpenAICompatibleLlmCapability {
    func makeChatQuery(
        kind: String,
        request: LlmInferenceRequest,
        messages: [ChatQuery.ChatCompletionMessageParam],
        maxOutputTokens: Int
    ) -> ChatQuery {
        var query = ChatQuery(
            messages: messages,
            model: request.modelID,
            maxCompletionTokens: maxOutputTokens
        )
        if kind != "openai" {
            query.maxTokens = maxOutputTokens
        }
        return query
    }
}
