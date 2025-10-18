//
//  LLMModelSetupView.swift
//  Valdis
//
//  Created by Alexander Vlasov on 13. 8. 2025..
//
import ComposableArchitecture
import SwiftUI

struct LLMModelSetupView: View {
    @EnvironmentObject var selection: SelectionContext
    @EnvironmentObject private var capabilitySelectionStore: StoreOf<CapabilitySelectionFeature>
    @Binding var isValid: Bool

    init(isValid: Binding<Bool> = .constant(true)) {
        self._isValid = isValid
    }

    var body: some View {
        let store = capabilitySelectionStore.scope(state: \.llm, action: \.llm)

        WithViewStore(store.scope(state: \.isSelectionValid)) { viewStore in
            Group {
                if let kind = selection.llmProvider?.providerKind {
                    switch kind {
                    case .ollama, .serverBacked:
                        OllamaModelSetupView(store: store)
                    default:
                        Text("Unsupported LLM provider: \(kind.rawValue)")
                            .foregroundColor(.red)
                    }
                } else {
                    Text("Please setup LLM provider").foregroundColor(.red)
                }
            }
            .onAppear { isValid = viewStore.state }
            .onChange(of: viewStore.state) { _, newValue in
                isValid = newValue
            }
        }
    }
}

