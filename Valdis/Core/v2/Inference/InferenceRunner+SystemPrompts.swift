import Foundation

extension InferenceRunner {
    func makeSystemPrompts(
        provider: ProviderSnapshot?,
        mode: PromptMode,
        params: LLMParams?
    ) -> [PromptChunk]? {
        guard let config = promptConfigResolver(provider, params) else { return nil }
        let language = "en"
        return promptOrchestrator.makeSystemPrompts(
            mode: mode,
            language: language,
            userCustomPrompt: params?.userCustomPrompt
        )
    }
}
