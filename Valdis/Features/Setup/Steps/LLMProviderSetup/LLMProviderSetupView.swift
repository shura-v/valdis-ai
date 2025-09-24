//
//  LLMProviderSetupView.swift
//  Valdis
//
//  Created by Alexander Vlasov on 12. 8. 2025..
//
import SwiftUI

struct LLMProviderSetupView: View {
    @EnvironmentObject var deps: AppDependencies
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
                    #if os(iOS)
                        RemoteServerSetupView(isValid: $isValid)
                    #elseif os(macOS)
                        OllamaSetupView(isValid: $isValid)
                    #endif
                default:
                    Text("Unsupported LLM provider: \(kind.rawValue)").foregroundColor(.red)
                }
            } else {
                Text("No LLM provider selected").foregroundColor(.gray)
            }
        }
    }
}
