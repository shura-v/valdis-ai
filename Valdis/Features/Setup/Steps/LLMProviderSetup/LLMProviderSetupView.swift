//
//  LLMProviderSetupView.swift
//  Valdis
//
//  Created by Alexander Vlasov on 12. 8. 2025..
//
import ComposableArchitecture
import Foundation
import SwiftUI

struct LLMProviderSetupView: View {
    @EnvironmentObject private var selection: SelectionContext
    @EnvironmentObject private var providerStore: StoreOf<LLMProviderSelectionFeature>
    @Binding private var isValid: Bool

    init(isValid: Binding<Bool> = .constant(true)) {
        self._isValid = isValid
    }

    var body: some View {
        WithViewStore(providerStore, observe: { $0 }) { viewStore in
            let providerKind = selection.llmProvider?.providerKind
            Group {
                if let kind = providerKind {
                    switch kind {
                    case .ollama:
                        OllamaSetupView(store: providerStore)
                    case .serverBacked:
                        ServerBackedProviderSetupView(isValid: $isValid)
                    default:
                        Text("Unsupported LLM provider: \(kind.rawValue)")
                            .foregroundColor(.red)
                    }
                } else {
                    Text("No LLM provider selected").foregroundColor(.gray)
                }
            }
            .onAppear { updateValidity(for: providerKind, viewStore: viewStore) }
            .onChange(of: viewStore.isValid) { _, newValue in
                guard selection.llmProvider?.providerKind == .ollama else { return }
                isValid = newValue
            }
            .onChange(of: selection.llmProvider?.providerKind) { _, newKind in
                updateValidity(for: newKind, viewStore: viewStore)
            }
            .task(id: LLMProviderSelectionIdentity(selection: selection)) {
                await loadSelection(into: viewStore)
            }
        }
    }

    private func updateValidity(
        for kind: ProviderKind?,
        viewStore: ViewStore<LLMProviderSelectionFeature.State, LLMProviderSelectionFeature.Action>
    ) {
        switch kind {
        case .ollama:
            isValid = viewStore.isValid
        case .serverBacked:
            isValid = false
        case .none:
            isValid = false
        default:
            isValid = false
        }
    }

    private func loadSelection(into viewStore: ViewStore<LLMProviderSelectionFeature.State, LLMProviderSelectionFeature.Action>) async {
        let providerData = await MainActor.run { () -> ProviderSnapshot? in
            guard let provider = selection.llmProvider else { return nil }
            return ProviderSnapshot(
                id: provider.id,
                kind: provider.providerKind,
                baseURL: provider.baseURL,
                keychainRef: provider.keychainRef
            )
        }

        guard let providerData, providerData.kind == .ollama else {
            await MainActor.run {
                _ = viewStore.send(.reset)
            }
            return
        }

        let hasSecret: Bool = {
            guard providerData.keychainRef.isEmpty == false else { return false }
            let stored = try? SecretRepo.shared.get(for: providerData.keychainRef)
            return stored?.isEmpty == false
        }()

        let payload = LLMProviderSelectionFeature.InitialPayload(
            instanceId: providerData.id,
            providerKind: providerData.kind,
            baseURL: providerData.baseURL.nonEmpty ?? LLMProviderSelectionFeature.State.defaultBaseURL,
            keychainRef: providerData.keychainRef,
            hasStoredSecret: hasSecret
        )

        await MainActor.run {
            _ = viewStore.send(.loadInitial(payload))
        }
    }
}

@MainActor
private struct LLMProviderSelectionIdentity: Equatable {
    var providerId: UUID?
    var updatedAt: Date?

    init(selection: SelectionContext) {
        providerId = selection.llmProvider?.id
        updatedAt = selection.llmProvider?.updatedAt
    }
}

private struct ProviderSnapshot {
    var id: UUID
    var kind: ProviderKind
    var baseURL: String
    var keychainRef: String
}
