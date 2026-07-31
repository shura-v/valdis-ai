//
//  CapabilitySetupView.swift
//  Valdis
//

import ComposableArchitecture
import SwiftUI

struct CapabilitySetupView: View {
    private let store: StoreOf<CapabilitySetupFeature>

    @EnvironmentObject private var appSettingsStore: StoreOf<AppSettingsFeature>
    @EnvironmentObject private var capabilityStore: StoreOf<CapabilityStore>
    @EnvironmentObject private var capabilitySelectionStore: StoreOf<CapabilitySelectionFeature>
    @EnvironmentObject private var sessionStateFeatureStore: StoreOf<SessionStateFeature>
    @State private var selectedLLMTab: LLMSetupTab = .provider

    init(store: StoreOf<CapabilitySetupFeature>) {
        self.store = store
    }

    var body: some View {
        let capabilityEntry = capabilityStore.state.entry(for: store.capability)
        let visibleProviders = capabilityEntry.providers.filter(\.isVisibleInCapabilitySetup)
        #if os(macOS)
            let availableProviders: [ProviderSnapshot]
            if store.capability == .llm {
                let oMLXProviders = visibleProviders.filter {
                    $0.params.openAICompatibleKind?.lowercased() == "openai-compatible"
                }
                availableProviders = oMLXProviders + visibleProviders.filter {
                    $0.params.openAICompatibleKind?.lowercased() != "openai-compatible"
                }
            } else {
                availableProviders = visibleProviders
            }
        #else
            let availableProviders = visibleProviders
        #endif
        let sessionState = sessionStateFeatureStore.state.sessionState(for: store.capability)
        let selectedProvider = availableProviders.first { $0.id == store.selectedProviderId }
        let visibleProviderKind = selectedProvider?.kind
        let providerConfigured = selectedProvider.map {
            _ in store.state.isProviderConfigured(sessionState: sessionState)
        } ?? false
        let sharedLanguage = appSettingsStore.languageCode

        return setupContent(
            availableProviders: availableProviders,
            sessionState: sessionState,
            selectedProvider: selectedProvider,
            visibleProviderKind: visibleProviderKind,
            providerConfigured: providerConfigured
        )
        .task {
            await store.send(.task).finish()
        }
        .task(id: capabilityEntry) {
            await store.send(.capabilityEntryUpdated(capabilityEntry)).finish()
        }
        .task(id: sharedLanguage) {
            guard store.capability == .llm else { return }
            await store.send(.setLanguageFromSettings(sharedLanguage)).finish()
        }
    }

    @ViewBuilder
    private func setupContent(
        availableProviders: [ProviderSnapshot],
        sessionState: SessionState?,
        selectedProvider: ProviderSnapshot?,
        visibleProviderKind: ProviderKind?,
        providerConfigured: Bool
    ) -> some View {
        if store.capability == .llm {
            LLMSetupView(
                store: store,
                availableProviders: availableProviders,
                sessionState: sessionState,
                selectedProvider: selectedProvider,
                visibleProviderKind: visibleProviderKind,
                providerConfigured: providerConfigured,
                selectedTab: $selectedLLMTab
            )
        } else {
            StandardCapabilitySetupView(
                store: store,
                capabilitySelectionStore: capabilitySelectionStore,
                availableProviders: availableProviders,
                sessionState: sessionState,
                selectedProvider: selectedProvider,
                visibleProviderKind: visibleProviderKind,
                providerConfigured: providerConfigured
            )
        }
    }
}
