//
//  LLMSetupViewModel.swift
//  Valdis
//
//  Created by super on 24.09.2025.
//

import SwiftUI

@MainActor
@Observable
final class LLMSetupViewModel {
    var models: [String] = []
    var selectedModel: String = ""
    var missingPreviouslySelectedModel: String?
    var isLoading: Bool = false
    var errorMessage: String? = nil

    func fetchModels(setupService: SetupService) async {
        if isLoading { return }
        isLoading = true

        defer { isLoading = false }

        do {
            let newModels = try await setupService.llm.getCurrentModels()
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
    }
}
