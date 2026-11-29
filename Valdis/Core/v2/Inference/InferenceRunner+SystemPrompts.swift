import Foundation

private let toolUsagePolicyPrompt = """
Tools are optional. Use a tool only when it is genuinely needed to answer accurately, access current/external data, or perform a requested action.
Tool-specific instructions below take priority over this general optional-tool policy.
If no tool is needed, answer directly in natural language.
You can still help with ordinary conversation, explanations, brainstorming, and creative writing without using tools.
Do not claim that you are unable to help merely because a request does not require a tool.
"""

func enabledToolPromptInstructions(
    for tools: [ToolDefinitionDTO]
) -> [String] {
    let hasEnabledTool = tools.contains(where: \.enabled)
    let specificInstructions = tools
        .filter(\.enabled)
        .compactMap(\.system_instruction)
    guard hasEnabledTool else {
        return []
    }
    return [toolUsagePolicyPrompt] + specificInstructions
}

extension StatelessPromptContext {
    func makeSystemPrompts(
        request: InferenceRequest,
        provider: ProviderSnapshot?,
        mode: PromptMode,
        params: LLMParams?
    ) async -> [PromptChunk]? {
        guard promptConfigResolver(provider, params) != nil else { return nil }
        let language = await resolvedPromptLanguage(for: request)
        var prompts = promptOrchestrator.makeSystemPrompts(
            mode: mode,
            language: language,
            globalSystemPrompt: request.globalSystemPrompt,
            provider: provider
        )
        for toolInstruction in enabledToolPromptInstructions(for: request.tools) {
            prompts.append(PromptChunk(role: .system, content: toolInstruction))
        }
        if let genderInstruction = promptVoiceGenderInstruction(for: request, mode: mode, provider: provider) {
            prompts.append(PromptChunk(role: .system, content: genderInstruction))
        }
        return prompts
    }

    private func promptVoiceGenderInstruction(
        for request: InferenceRequest,
        mode: PromptMode,
        provider: ProviderSnapshot?
    ) -> String? {
        guard mode == .text || mode == .voice else { return nil }
        guard provider?.kind != .apple else { return nil }
        guard let resolved = request.voiceGenderHint?.normalizedForInference else { return nil }
        switch resolved {
        case .female:
            return """
            Follow this strictly in this reply: speak in a feminine voice style.
            When the language has grammatical gender, use feminine self-reference and agreement consistently.
            The user's gender is unknown: do not infer it and address the user neutrally.
            """
        case .male, .unknown:
            return """
            Follow this strictly in this reply: speak in a masculine voice style.
            When the language has grammatical gender, use masculine self-reference and agreement consistently.
            The user's gender is unknown: do not infer it and address the user neutrally.
            """
        }
    }
}
