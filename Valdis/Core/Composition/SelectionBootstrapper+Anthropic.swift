import Foundation

extension SelectionBootstrapper {
    func createAnthropicSeed(storage: Storage) async {
        _ = await storage.providerInstances.create(
            capability: .llm,
            providerKind: .anthropic,
            label: "Anthropic (Claude)",
            baseURL: ProviderDefaults.LLM.Anthropic.baseURL,
            authKind: AuthKind.bearer
        )
    }
}
