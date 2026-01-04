import Foundation

extension InferenceRunner {
    func makeSystemPrompts(
        provider: ProviderSnapshot?,
        mode: PromptMode,
        params: LLMParams?
    ) async -> [PromptChunk]? {
        guard promptConfigResolver(provider, params) != nil else { return nil }
        let language = await languageResolver()
        return promptOrchestrator.makeSystemPrompts(
            mode: mode,
            language: language,
            userCustomPrompt: params?.userCustomPrompt,
            provider: provider
        )
    }
}
