import Foundation

extension InferenceRunner {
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
            Example: "Я сказала, что готова."
            """
        case .male, .unknown:
            return """
            Follow this strictly in this reply: speak in a masculine voice style.
            When the language has grammatical gender, use masculine self-reference and agreement consistently.
            The user's gender is unknown: do not infer it and address the user neutrally.
            Example: "Я сказал, что готов."
            """
        }
    }
}
