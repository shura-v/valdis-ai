//
//  LLMModelSetupView.swift
//  Valdis
//
//  Created by Alexander Vlasov on 13. 8. 2025..
//
import SwiftUI

struct LLMModelSetupView: View {
    @EnvironmentObject var selection: SelectionContext
    @Binding var isValid: Bool

    init(isValid: Binding<Bool> = .constant(true)) {
        self._isValid = isValid
    }

    var body: some View {
        Group {
            if let kind = selection.llmProvider?.providerKind {
                switch kind {
                case .ollama:
                    OllamaModelSetupView(isValid: $isValid)
                default:
                    Text("Unsupported LLM provider: \(kind.rawValue)").foregroundColor(.red)
                }
            } else {
                Text("Please setup LLM provider").foregroundColor(.red)
            }
        }
    }
}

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
