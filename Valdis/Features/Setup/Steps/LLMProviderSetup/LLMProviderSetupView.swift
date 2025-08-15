//
//  LLMProviderSetupView.swift
//  Valdis
//
//  Created by Alexander Vlasov on 12. 8. 2025..
//
import SwiftUI

struct LLMProviderSetupView: View {
    @EnvironmentObject private var deps: AppDependencies
    @Binding var isValid: Bool

    init(isValid: Binding<Bool>) {
        self._isValid = isValid
    }

    var body: some View {
        switch (deps.settings.llmProviderKind) {
            case .ollama:
                OllamaSetupView(isValid: self._isValid)
        }
    }
}
