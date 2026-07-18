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

    func createOpenAICompatibleSeed(storage: Storage) async {
        let openAICompatibleParams = ProviderInstanceParams(openAICompatibleKind: "openai-compatible")
        _ = await storage.providerInstances.create(
            capability: .llm,
            providerKind: .openAICompatible,
            label: "OpenAI Compatible",
            baseURL: ProviderDefaults.LLM.OpenAICompatible.customBaseURL,
            authKind: AuthKind.none,
            params: openAICompatibleParams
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

    func createDeepSeekSeed(storage: Storage) async {
        let deepSeekParams = ProviderInstanceParams(openAICompatibleKind: "deepseek")
        _ = await storage.providerInstances.create(
            capability: .llm,
            providerKind: .openAICompatible,
            label: "DeepSeek",
            baseURL: ProviderDefaults.LLM.OpenAICompatible.deepSeekBaseURL,
            authKind: AuthKind.bearer,
            params: deepSeekParams
        )
    }

    func createGrokSeed(storage: Storage) async {
        let grokParams = ProviderInstanceParams(openAICompatibleKind: "grok")
        _ = await storage.providerInstances.create(
            capability: .llm,
            providerKind: .openAICompatible,
            label: "xAI (Grok)",
            baseURL: ProviderDefaults.LLM.OpenAICompatible.grokBaseURL,
            authKind: AuthKind.bearer,
            params: grokParams
        )
    }

    func createLMStudioSeed(storage: Storage) async {
        let lmStudioParams = ProviderInstanceParams(openAICompatibleKind: "lmstudio")
        _ = await storage.providerInstances.create(
            capability: .llm,
            providerKind: .openAICompatible,
            label: "LM Studio",
            baseURL: ProviderDefaults.LLM.OpenAICompatible.lmStudioBaseURL,
            authKind: AuthKind.bearer,
            params: lmStudioParams
        )
    }
}
