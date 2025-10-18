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
                case .ollama, .serverBacked:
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

