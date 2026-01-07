import Foundation

extension SelectionBootstrapper {
    func createOpenAISeed(storage: Storage) async {
        let openAIParams = ProviderInstanceParams(openAICompatibleKind: "openai")
        _ = await storage.providerInstances.create(
            capability: .llm,
            providerKind: .openAICompatible,
            label: "OpenAI",
            baseURL: ProviderDefaults.LLM.OpenAICompatible.openAIBaseURL,
            authKind: AuthKind.bearer,
            params: openAIParams
        )
    }

    func createOpenRouterSeed(storage: Storage) async {
        let openRouterParams = ProviderInstanceParams(openAICompatibleKind: "openrouter")
        _ = await storage.providerInstances.create(
            capability: .llm,
            providerKind: .openAICompatible,
            label: "OpenRouter",
            baseURL: ProviderDefaults.LLM.OpenAICompatible.openRouterBaseURL,
            authKind: AuthKind.bearer,
            params: openRouterParams
        )
    }
}
