//
//  ProviderConfigurationSection.swift
//  Valdis
//

import ComposableArchitecture
import SwiftUI

struct ServerBackedProviderConfiguration: View {
    let store: StoreOf<CapabilitySetupFeature>
    let sessionState: SessionState?

    var body: some View {
        let modeStore = store.scope(state: \.mode, action: \.mode)
        if let providerStore = modeStore.scope(state: \.serverBacked, action: \.serverBacked) {
            ServerBackedSetupView(store: providerStore, sessionState: sessionState)
        }
    }
}

struct ProviderConfigurationSection: View {
    let store: StoreOf<CapabilitySetupFeature>
    let capability: Capability
    let sessionState: SessionState?
    let selectedProvider: ProviderSnapshot?
    let visibleProviderKind: ProviderKind?

    @Dependency(\.systemSettingsClient) private var systemSettingsClient

    var body: some View {
        Group {
            if let selectedProvider, selectedProvider.kind == .serverBacked {
                ServerBackedProviderConfiguration(store: store, sessionState: sessionState)
            } else if selectedProvider != nil {
                Section(header: Text("Configuration")) {
                    ProviderConfigurationContent(
                        store: store,
                        capability: capability,
                        sessionState: sessionState
                    )
                }
            } else {
                Section {
                    ContentUnavailableView("Select a provider", systemImage: "wand.and.stars")
                }
            }

            #if os(iOS)
                if CapabilitySetupFooter.shouldShow(capability: capability, providerKind: visibleProviderKind) {
                    Section(
                        footer: CapabilitySetupFooter(
                            capability: capability,
                            providerKind: visibleProviderKind,
                            provider: selectedProvider,
                            systemSettingsClient: systemSettingsClient
                        )
                    ) {
                        EmptyView()
                    }
                }
            #endif
        }
    }
}

struct ProviderConfigurationContent: View {
    let store: StoreOf<CapabilitySetupFeature>
    let capability: Capability
    let sessionState: SessionState?

    var body: some View {
        let modeStore = store.scope(state: \.mode, action: \.mode)

        switch modeStore.state {
        case .idle:
            VStack {
                ContentUnavailableView("Select a provider", systemImage: "wand.and.stars")
            }
            .frame(maxWidth: .infinity, alignment: .center)

        case .ollama:
            if let providerStore = modeStore.scope(state: \.ollama, action: \.ollama) {
                OllamaSetupView(store: providerStore, sessionState: sessionState)
            }

        case .openAICompatible:
            if let providerStore = modeStore.scope(state: \.openAICompatible, action: \.openAICompatible) {
                OpenAICompatibleSetupView(store: providerStore, sessionState: sessionState)
            }

        case .anthropic:
            if let providerStore = modeStore.scope(state: \.anthropic, action: \.anthropic) {
                AnthropicSetupView(store: providerStore, sessionState: sessionState)
            }

        case .serverBacked:
            if let providerStore = modeStore.scope(state: \.serverBacked, action: \.serverBacked) {
                ServerBackedSetupView(store: providerStore, sessionState: sessionState)
            }

        case .apple:
            if let providerStore = modeStore.scope(state: \.apple, action: \.apple) {
                AppleProviderSection(
                    capability: capability,
                    isConfigured: providerStore.state.isValid,
                    errorMessage: appleConfigurationError
                )
            }

        case .whisper:
            if let providerStore = modeStore.scope(state: \.whisper, action: \.whisper) {
                WhisperProviderSection(isConfigured: providerStore.state.isValid)
            }

        case .ttsKit:
            if let providerStore = modeStore.scope(state: \.ttsKit, action: \.ttsKit) {
                TtsKitProviderSection(isConfigured: providerStore.state.isValid)
            }
        }
    }

    private var appleConfigurationError: String? {
        guard capability == .llm else { return nil }
        guard let sessionState, sessionState.phase == .failed else { return nil }
        return sessionState.failure?.displayMessage
    }
}
