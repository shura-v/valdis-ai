//
//  ModelSetupViewModel.swift
//  Valdis
//
//  Created by Alexander Vlasov on 14. 8. 2025..
//
import Observation


@Observable
final class ModelSetupViewModel {
    // UI state
    var models: [String] = []
    var selectedModel: String? = nil
    var isLoading: Bool = false
    var errorMessage: String? = nil

    func fetchModels(deps: AppDependencies) async {
        await MainActor.run {
            self.isLoading = true
            self.errorMessage = nil
        }
        
        do {
            let names = try await deps.llmRepo.availableModels(kind: deps.appProfileRepo.currentLLMKind())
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
