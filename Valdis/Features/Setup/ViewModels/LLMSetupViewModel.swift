//
//  LLMSetupViewModel.swift
//  Valdis
//
//  Created by Alexander Vlasov on 14. 8. 2025..
//
import Observation


@Observable
final class LLMSetupViewModel {
    var models: [String] = []
    var selectedModel: String? = nil
    var isLoading: Bool = false
    var errorMessage: String? = nil

    func fetchModels(deps: AppDependencies, kind: ProviderKind, baseURL: String = "", keychainRef: String = "") async {
        await MainActor.run {
            self.isLoading = true
            self.errorMessage = nil
        }
        
        do {
            let llm = await MainActor.run {
                deps.makeLLMFacade(kind: kind, baseURL: baseURL, keychainRef: keychainRef)
            }
            let names = try await llm.listModels()
            await MainActor.run {
                self.models = names
                if self.selectedModel == nil { self.selectedModel = self.models.first }
                self.isLoading = false
            }
        } catch {
            await MainActor.run {
                self.isLoading = false
                self.errorMessage = "Failed to fetch models: \(error.localizedDescription)"
            }
        }
    }
}
