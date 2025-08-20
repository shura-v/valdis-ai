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
    @State private var isBootstrapping: Bool = false

    init(isValid: Binding<Bool> = .constant(true)) {
        self._isValid = isValid
    }

    var body: some View {
        Group {
            if let kind = selection.llm?.providerKind {
                switch kind {
                case .ollama:
                    OllamaSetupView(isValid: $isValid)
                default:
                    Text("Unsupported LLM provider: \(kind.rawValue)").foregroundColor(.red)
                }
            } else {
                VStack(spacing: 12) {
                    ProgressView()
                    Text("Preparing your first LLM provider…").foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: selection.llm?.providerKind) {
            /// First launch — create default instance once

            guard selection.llm == nil, !isBootstrapping else { return }
            isBootstrapping = true
            defer { isBootstrapping = false }

            let inst = deps.providerInstances.create(
                capability: .llm,
                providerKind: .ollama,
                baseURL: ProviderDefaults.LLM.Ollama.localBaseURL,
                secret: ""
            )
            deps.applySelection(
                capability: .llm,
                providerKind: .ollama,
                instanceId: inst.id
            )
        }
    }
}
