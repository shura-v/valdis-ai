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
        return promptOrchestrator.makeSystemPrompts(
            mode: mode,
            language: language,
            userCustomPrompt: params?.userCustomPrompt,
            provider: provider
        )
    }
}
