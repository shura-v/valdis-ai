//
//  LLMSetupViewModel.swift
//  Valdis
//
//  Created by Alexander Vlasov on 14. 8. 2025..
//
import Observation

@MainActor
@Observable
final class LLMSetupViewModel {
    var models: [String] = []
    var selectedModel: String = ""
    var missingPreviouslySelectedModel: String?
    var isLoading: Bool = false
    var errorMessage: String? = nil

    func fetchModels(deps: AppDependencies, kind: ProviderKind?, baseURL: String, keychainRef: String) async {
        if isLoading { return }
        isLoading = true
        defer { isLoading = false }

        if let k = kind {
            do {
                let llm = deps.makeLLMFacade(kind: k, baseURL: baseURL, keychainRef: keychainRef)
                let newModels = try await llm.listModels()
                if let first = newModels.first {
                    if selectedModel.isEmpty {
                        selectedModel = first
                    }
                    missingPreviouslySelectedModel = newModels.contains(selectedModel) ? nil : selectedModel
                }
                models = newModels
                errorMessage = nil
            } catch {
                errorMessage = error.localizedDescription
            }
        } else {
            errorMessage = "Unknown provider kind"
        }
    }
}
