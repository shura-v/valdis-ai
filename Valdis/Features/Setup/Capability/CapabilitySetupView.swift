//
//  CapabilitySetupView.swift
//  Valdis
//
//

import ComposableArchitecture
import Foundation
import SwiftUI

private enum LLMSetupTab: Hashable {
    case provider
    case model
    case prompts
}

struct CapabilitySetupView: View {
    private let store: StoreOf<CapabilitySetupFeature>

    @EnvironmentObject private var appSettingsStore: StoreOf<AppSettingsFeature>
    @EnvironmentObject private var capabilityStore: StoreOf<CapabilityStore>
    @EnvironmentObject private var capabilitySelectionStore: StoreOf<CapabilitySelectionFeature>
    @EnvironmentObject private var sessionStateFeatureStore: StoreOf<SessionStateFeature>
    @Dependency(\.systemSettingsClient) private var systemSettingsClient
    @State private var selectedLLMTab: LLMSetupTab = .provider

    init(store: StoreOf<CapabilitySetupFeature>) {
        self.store = store
    }

    var body: some View {
        let capabilityEntry = capabilityStore.state.entry(for: store.capability)
        let availableProviders = capabilityEntry.providers.filter(\.isVisibleInCapabilitySetup)
        let sessionState = activeSessionState()
        let selectedProvider = availableProviders.first { $0.id == store.selectedProviderId }
        let visibleProviderKind = selectedProvider?.kind
        let providerConfigured =
            selectedProvider == nil
            ? false
            : store.state.isProviderConfigured(sessionState: sessionState)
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
        .onDisappear {
        }
    }
}

extension CapabilitySetupView {
    @ViewBuilder
    private func setupContent(
        availableProviders: [ProviderSnapshot],
        sessionState: SessionState?,
        selectedProvider: ProviderSnapshot?,
        visibleProviderKind: ProviderKind?,
        providerConfigured: Bool
    ) -> some View {
        if store.capability == .llm {
            llmSetupContent(
                availableProviders: availableProviders,
                sessionState: sessionState,
                selectedProvider: selectedProvider,
                visibleProviderKind: visibleProviderKind,
                providerConfigured: providerConfigured
            )
        } else {
            standardSetupContent(
                availableProviders: availableProviders,
                sessionState: sessionState,
                selectedProvider: selectedProvider,
                visibleProviderKind: visibleProviderKind,
                providerConfigured: providerConfigured
            )
        }
    }

    private func standardSetupContent(
        availableProviders: [ProviderSnapshot],
        sessionState: SessionState?,
        selectedProvider: ProviderSnapshot?,
        visibleProviderKind: ProviderKind?,
        providerConfigured: Bool
    ) -> some View {
        SetupContainerView(title: title(for: store.capability, providerKind: visibleProviderKind)) {
            Form {
                providerSelectionSection(providerSnapshots: availableProviders)

                if let selectedProvider, selectedProvider.kind == .serverBacked {
                    serverBackedSetupSections(sessionState: sessionState)
                } else if selectedProvider != nil {
                    Section(header: Text("Configuration")) {
                        providerSetupSection(sessionState: sessionState)
                    }
                }

                if providerConfigured {
                    Section(
                        header: Text(resourceHeader(for: store.capability, providerKind: store.providerKind)),
                        footer: resourceFooter(for: store.capability, providerKind: store.providerKind)
                    ) {
                        resourceSection()
                    }
                }

                #if os(iOS)
                    if shouldShowFooter(for: store.capability, providerKind: visibleProviderKind) {
                        Section(
                            footer: footer(
                                for: store.capability,
                                providerKind: visibleProviderKind,
                                provider: selectedProvider
                            )
                        ) {
                            EmptyView()
                        }
                    }
                #endif
            }
            .styledForm()
            #if os(macOS)
                footer(
                    for: store.capability,
                    providerKind: visibleProviderKind,
                    provider: selectedProvider
                )
            #endif
        }
    }

    private func llmSetupContent(
        availableProviders: [ProviderSnapshot],
        sessionState: SessionState?,
        selectedProvider: ProviderSnapshot?,
        visibleProviderKind: ProviderKind?,
        providerConfigured: Bool
    ) -> some View {
        SetupContainerView(title: title(for: .llm, providerKind: visibleProviderKind)) {
            VStack(spacing: 0) {
                llmTabPicker(providerConfigured: providerConfigured)
                    .padding(.horizontal, 16)
                    #if os(iOS)
                        .padding(.bottom, 16)
                    #else
                        .padding(.top, 16)
                    #endif

                Form {
                    switch effectiveLLMTab(providerConfigured: providerConfigured) {
                    case .provider:
                        Section {
                            providerSelectionSection(providerSnapshots: availableProviders)
                        }
                        providerConfigurationTab(
                            sessionState: sessionState,
                            selectedProvider: selectedProvider,
                            visibleProviderKind: visibleProviderKind
                        )
                    case .model:
                        modelSettingsTab(visibleProviderKind: visibleProviderKind)
                    case .prompts:
                        promptsTab(visibleProviderKind: visibleProviderKind)
                    }
                }
                .styledForm()
            }
            #if os(macOS)
                footer(
                    for: .llm,
                    providerKind: visibleProviderKind,
                    provider: selectedProvider
                )
            #endif
        }
    }

    private func effectiveLLMTab(providerConfigured: Bool) -> LLMSetupTab {
        providerConfigured ? selectedLLMTab : .provider
    }

    private func llmTabBinding(providerConfigured: Bool) -> Binding<LLMSetupTab> {
        Binding(
            get: {
                effectiveLLMTab(providerConfigured: providerConfigured)
            },
            set: { tab in
                selectedLLMTab = providerConfigured ? tab : .provider
            }
        )
    }

    private func llmTabPicker(providerConfigured: Bool) -> some View {
        Picker("", selection: llmTabBinding(providerConfigured: providerConfigured)) {
            Text("Provider")
                .tag(LLMSetupTab.provider)
            if providerConfigured {
                Text("Model")
                    .tag(LLMSetupTab.model)
                Text("Prompts")
                    .tag(LLMSetupTab.prompts)
            }
        }
        .pickerStyle(.segmented)
    }

    private func providerConfigurationTab(
        sessionState: SessionState?,
        selectedProvider: ProviderSnapshot?,
        visibleProviderKind: ProviderKind?
    ) -> some View {
        Group {
            if let selectedProvider, selectedProvider.kind == .serverBacked {
                serverBackedSetupSections(sessionState: sessionState)
            } else if selectedProvider != nil {
                Section(header: Text("Configuration")) {
                    providerSetupSection(sessionState: sessionState)
                }
            } else {
                Section {
                    ContentUnavailableView("Select a provider", systemImage: "wand.and.stars")
                }
            }

            #if os(iOS)
                if shouldShowFooter(for: .llm, providerKind: visibleProviderKind) {
                    Section(
                        footer: footer(
                            for: .llm,
                            providerKind: visibleProviderKind,
                            provider: selectedProvider
                        )
                    ) {
                        EmptyView()
                    }
                }
            #endif
        }
    }

    private func modelSettingsTab(visibleProviderKind: ProviderKind?) -> some View {
        Section(
            header: Text(resourceHeader(for: .llm, providerKind: visibleProviderKind)),
            footer: resourceFooter(for: .llm, providerKind: visibleProviderKind)
        ) {
            resourceSection(llmMode: .modelSettings)
        }
    }

    private func promptsTab(visibleProviderKind: ProviderKind?) -> some View {
        resourceSection(llmMode: .prompts)
    }
}

// MARK: - Provider selection

extension CapabilitySetupView {
    @ViewBuilder
    fileprivate func providerSelectionSection(providerSnapshots: [ProviderSnapshot]) -> some View {
        Section {
            if providerSnapshots.isEmpty {
                Text("No providers configured")
                    .foregroundStyle(.secondary)
            } else {
                Picker("Provider", selection: providerBinding()) {
                    ForEach(providerSnapshots) { snapshot in
                        Text(providerLabel(for: snapshot))
                            .tag(Optional(snapshot.id))
                    }
                }
                .pickerStyle(.menu)

                if let conflictMessage = providerConflictMessage(
                    capability: store.capability,
                    selectedProviderId: store.selectedProviderId,
                    providerSnapshots: providerSnapshots
                ) {
                    Label(conflictMessage, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                }
            }
        }
    }

    fileprivate func providerSummary(snapshot: ProviderSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(providerLabel(for: snapshot))
                .font(.headline)
            Text(snapshot.subtitle)
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }

    fileprivate func providerBinding() -> Binding<UUID?> {
        Binding(
            get: { store.selectedProviderId },
            set: { newValue in
                store.send(.selectProvider(newValue))
            }
        )
    }
}

// MARK: - Provider setup
extension CapabilitySetupView {
    @ViewBuilder
    func serverBackedSetupSections(sessionState: SessionState?) -> some View {
        let modeStore = store.scope(state: \.mode, action: \.mode)

        if let providerStore = modeStore.scope(state: \.serverBacked, action: \.serverBacked) {
            ServerBackedSetupView(store: providerStore, sessionState: sessionState)
        }
    }

    @ViewBuilder
    func providerSetupSection(sessionState: SessionState?) -> some View {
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
                    capability: store.capability,
                    isConfigured: providerStore.state.isValid,
                    errorMessage: appleConfigurationError(sessionState: sessionState)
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
}

extension CapabilitySetupView {
    @ViewBuilder
    fileprivate func resourceSection(
        llmMode: ProviderSettingsSetupView.Mode = .modelSettings
    ) -> some View {
        switch store.capability {
        case .llm:
            let resourceStore = capabilitySelectionStore.scope(
                state: \.llm,
                action: \.llm
            )
            ProviderSettingsSetupView(store: resourceStore, mode: llmMode)

        case .stt:
            let resourceStore = capabilitySelectionStore.scope(
                state: \.stt,
                action: \.stt
            )
            WhisperSetupView(store: resourceStore)

        case .tts:
            let resourceStore = capabilitySelectionStore.scope(
                state: \.tts,
                action: \.tts
            )
            AppleTTSSetupView(store: resourceStore)
        }
    }
}

// MARK: - Helpers

extension CapabilitySetupView {
    private func providerConflictMessage(
        capability: Capability,
        selectedProviderId: UUID?,
        providerSnapshots: [ProviderSnapshot]
    ) -> String? {
        guard capability == .llm else { return nil }
        guard appSettingsStore.isLocalRealtimeServerEnabled else { return nil }
        guard let selectedId = selectedProviderId,
            let snapshot = providerSnapshots.first(where: { $0.id == selectedId }),
            snapshot.kind == .serverBacked
        else {
            return nil
        }
        return CapabilitySetupFeature.State.serverBackedConflictMessage
    }

    private func activeSessionState() -> SessionState? {
        sessionStateFeatureStore.state.sessionState(for: store.capability)
    }

    fileprivate func title(for capability: Capability, providerKind: ProviderKind?) -> String {
        switch (capability, providerKind) {
        case (.llm, _):
            return "Poke your llama"
        case (.stt, _):
            return "Teach it to listen"
        case (.tts, _):
            return "Give it a voice"
        }
    }

    fileprivate func providerLabel(for snapshot: ProviderSnapshot) -> String {
        guard store.capability == .llm else {
            return snapshot.displayName
        }
        switch snapshot.kind {
        case .serverBacked:
            #if os(macOS)
                return "Another Mac"
            #else
                return "Your Mac"
            #endif
        case .apple:
            return "Apple on-device"
        default:
            return snapshot.displayName
        }
    }

    @ViewBuilder
    fileprivate func footer(
        for capability: Capability,
        providerKind: ProviderKind?,
        provider: ProviderSnapshot?
    ) -> some View {
        switch (capability, providerKind) {
        case (.llm, .ollama):
            ollamaFooter
        case (.llm, .openAICompatible):
            openAICompatibleFooter(provider: provider)
        case (.llm, .anthropic):
            anthropicFooter
        case (.llm, .serverBacked):
            serverBackedFooter
        case (.llm, .apple):
            appleLlmFooter
        case (.stt, _):
            whisperFooter
        case (.tts, .ttsKit):
            ttsKitFooter
        case (.tts, _):
            appleFooter
        default:
            EmptyView()
        }
    }

    private func shouldShowFooter(for capability: Capability, providerKind: ProviderKind?) -> Bool {
        switch (capability, providerKind) {
        case (.llm, .ollama),
            (.llm, .openAICompatible),
            (.llm, .anthropic),
            (.llm, .serverBacked),
            (.llm, .apple),
            (.stt, _),
            (.tts, .apple),
            (.tts, .ttsKit):
            return true
        default:
            return false
        }
    }

    @ViewBuilder
    private func setupFooterContainer<Content: View>(
        @ViewBuilder _ content: @escaping () -> Content
    ) -> some View {
        #if os(iOS)
            SetupFormFooterView(content: content)
        #else
            SetupFooterView(content: content)
        #endif
    }

    fileprivate func resourceHeader(for capability: Capability, providerKind: ProviderKind?) -> String {
        switch capability {
        case .llm:
            return "Summon your llama"
        case .stt:
            switch providerKind {
            case .whisper:
                return "Catch your whisper"
            default:
                return ""
            }
        case .tts:
            switch providerKind {
            case .apple:
                return "Let it speak for you"
            case .ttsKit:
                return "Make it speak"
            default:
                return ""
            }
        }
    }

    @ViewBuilder
    fileprivate func resourceFooter(for capability: Capability, providerKind: ProviderKind?) -> some View {
        switch capability {
        case .stt:
            Text(sttResourceFooterText)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.leading)
                .lineLimit(nil)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        default:
            EmptyView()
        }
    }

    private var sttResourceFooterText: String {
        "Some models hallucinate more than others — pick conservatively if accuracy matters."
    }

    fileprivate var ollamaFooter: some View {
        return setupFooterContainer {
            SetupFooterText("Requires Ollama running locally or on your network.")
            #if os(macOS)
                SetupFooterText("On this Mac: install and run Ollama, then press “Poke”.")
            #endif
            SetupFooterText("On another Mac/PC: keep Ollama running and enter its address here.")
            SetupFooterText("Add a Bearer token if your server requires it.")
            #if os(macOS)
                SetupFooterLink(
                    title: "Download Ollama",
                    url: URL(string: "https://ollama.com/download/mac")!
                )
            #endif
        }
    }

    fileprivate func openAICompatibleFooter(provider: ProviderSnapshot?) -> some View {
        let kind = provider?.params.openAICompatibleKind?.lowercased()
        return setupFooterContainer {
            switch kind {
            case "openrouter":
                SetupFooterText("OpenRouter is ready. Just add your API key to start chatting.")
                SetupFooterLink(
                    title: "Get an OpenRouter API key",
                    url: URL(string: "https://openrouter.ai")!
                )
            case "deepseek":
                SetupFooterText("DeepSeek is ready. Add your API key to start chatting.")
                SetupFooterLink(
                    title: "Get a DeepSeek API key",
                    url: URL(string: "https://platform.deepseek.com")!
                )
            case "openai":
                SetupFooterText("OpenAI is ready. Just add your API key to start chatting.")
                SetupFooterLink(
                    title: "Get an OpenAI API key",
                    url: URL(string: "https://platform.openai.com")!
                )
            case "grok":
                SetupFooterText("Grok is ready. Just add your API key to start chatting.")
                SetupFooterLink(
                    title: "Get an xAI API key",
                    url: URL(string: "https://docs.x.ai/docs/tutorial")!
                )
            case "lmstudio":
                SetupFooterText(
                    "To let \(AppEnvironment.shared.appName) work with LM Studio, enable Local Server. [See the docs](https://lmstudio.ai/docs/developer/core/server#running-the-server)."
                )
                SetupFooterLink(
                    title: "Download LM Studio",
                    url: URL(string: "https://lmstudio.ai/download")!
                )
            default:
                EmptyView()
            }
        }
    }

    fileprivate var anthropicFooter: some View {
        setupFooterContainer {
            SetupFooterText("Anthropic Claude is ready. Add your API key to start chatting.")
            SetupFooterLink(
                title: "Get an Anthropic API key",
                url: URL(string: "https://platform.claude.com/settings/keys")!
            )
        }
    }

    fileprivate var serverBackedFooter: some View {
        setupFooterContainer {
            SetupFooterText(
                "Keep \(AppEnvironment.shared.appName) running on a Mac and expose its server.\nEnter its address, then tap “Poke”."
            )
        }
    }

    fileprivate var whisperFooter: some View {
        setupFooterContainer {
            SetupFooterText(
                "WhisperKit is an awesome open source library for on-device speech to text."
            )
            SetupFooterLink(
                title: "Check out WhisperKit on GitHub",
                url: URL(string: "https://github.com/argmaxinc/WhisperKit")!
            )
        }
    }

    fileprivate var appleFooter: some View {
        setupFooterContainer {
            SetupFooterText(
                "To install or manage voices, go to Settings → **Spoken Content**."
            )
            SetupFooterText("Note: We recommend Enhanced and Premium voices. Siri voices are not supported.")
                .padding(.bottom, 4)
            #if os(macOS)
                Button("Open System Settings") {
                    Task { await systemSettingsClient.open(.spokenContent) }
                }
            #endif
        }
    }

    fileprivate var ttsKitFooter: some View {
        setupFooterContainer {
            SetupFooterText(
                "TTSKit is an awesome open source library for on-device text to speech."
            )
            SetupFooterLink(
                title: "Check out WhisperKit on GitHub",
                url: URL(string: "https://github.com/argmaxinc/WhisperKit")!
            )
        }
    }

    fileprivate var appleLlmFooter: some View {
        setupFooterContainer {
            SetupFooterText("Apple Foundation Models support in Valdis is beta.")
            SetupFooterText("Valdis is still taming the Apple llama 🦙🍏")
            SetupFooterText("If you’re not sure, use Ollama or an API provider instead.")
        }
    }

    private func appleConfigurationError(sessionState: SessionState?) -> String? {
        guard store.capability == .llm else { return nil }
        guard let sessionState, sessionState.phase == .failed else { return nil }
        return sessionState.failure?.displayMessage
    }

}

// MARK: - Supporting types

private struct AppleProviderSection: View {
    var capability: Capability
    var isConfigured: Bool
    var errorMessage: String?

    var body: some View {
        if let errorMessage = errorMessage?.nonBlank {
            Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
        } else if isConfigured {
            Text(readyText)
        } else {
            Text(missingText)
                .foregroundStyle(.secondary)
        }
    }

    private var readyText: String {
        switch capability {
        case .llm:
            return "Llama is awake and ready 🍏🦙"
        case .tts:
            return "Text-to-Speech is ready 🍎"
        case .stt:
            return "Apple provider is ready"
        }
    }

    private var missingText: String {
        switch capability {
        case .llm:
            return "No Apple Foundation provider found"
        case .tts:
            return "No Apple TTS provider found"
        case .stt:
            return "No Apple provider found"
        }
    }
}

private struct WhisperProviderSection: View {
    var isConfigured: Bool

    var body: some View {
        if isConfigured {
            Text("On-device Whisper is ready 🤫")
        } else {
            Text("No Whisper provider found")
                .foregroundStyle(.secondary)
        }
    }
}

private struct TtsKitProviderSection: View {
    var isConfigured: Bool

    var body: some View {
        if isConfigured {
            Text("TTSKit is ready to speak 🗣️")
        } else {
            Text("TTSKit needs its model setup before it can speak.")
                .foregroundStyle(.secondary)
        }
    }
}
