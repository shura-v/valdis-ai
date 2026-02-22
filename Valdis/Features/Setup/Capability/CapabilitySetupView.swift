//
//  CapabilitySetupView.swift
//  Valdis
//
//  Created by OpenAI Assistant on 2025-10-30.
//

import ComposableArchitecture
import Foundation
import SwiftUI

struct CapabilitySetupView: View {
    private let store: StoreOf<CapabilitySetupFeature>

    @EnvironmentObject private var appSettingsStore: StoreOf<AppSettingsFeature>
    @EnvironmentObject private var capabilityStore: StoreOf<CapabilityStore>
    @EnvironmentObject private var capabilitySelectionStore: StoreOf<CapabilitySelectionFeature>
    @EnvironmentObject private var sessionStateFeatureStore: StoreOf<SessionStateFeature>

    init(store: StoreOf<CapabilitySetupFeature>) {
        self.store = store
    }

    var body: some View {
        let capabilityEntry = capabilityStore.withState { $0.entry(for: store.capability) }
        let sessionState = activeSessionState()
        let providerConfigured = store.withState { $0.isProviderConfigured(sessionState: sessionState) }
        let sharedLanguage = appSettingsStore.withState { $0.languageCode }

        return SetupContainerView(title: title(for: store.capability, providerKind: store.providerKind)) {
            Form {
                if store.capability == .llm {
                    languageSelection
                }

                Section {
                    providerSelectionSection(providerSnapshots: capabilityEntry.providers)
                }

                if store.providerKind == .serverBacked {
                    serverBackedSetupSections(sessionState: sessionState)
                } else {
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
                    if shouldShowFooter(for: store.capability, providerKind: store.providerKind) {
                        Section(
                            footer: footer(
                                for: store.capability,
                                providerKind: store.providerKind,
                                provider: capabilityEntry.provider
                            )
                        ) {
                            EmptyView()
                        }
                    }
                #endif
            }
            .padding(.top, 4)
            .styledForm()
            #if os(macOS)
                footer(
                    for: store.capability,
                    providerKind: store.providerKind,
                    provider: capabilityEntry.provider
                )
            #endif
        }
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

// MARK: - Language selection
extension CapabilitySetupView {
    fileprivate var languageSelection: some View {
        Section {
            if store.isLoadingLanguages && store.availableLanguages.isEmpty {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Loading languages…")
                        .foregroundStyle(.secondary)
                }
            } else if store.availableLanguages.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("No system voices found yet.")
                        .foregroundStyle(.secondary)
                    Button("Reload") {
                        store.send(.loadLanguages)
                    }
                    .disabled(store.isLoadingLanguages)
                }
            } else {
                Picker("Preferred language", selection: languageBinding()) {
                    ForEach(languageOptions()) { option in
                        Text(option.label).tag(option.code)
                    }
                }
                .pickerStyle(.menu)

                Text("Applied across chat, speech input, and voice responses.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func languageBinding() -> Binding<String> {
        Binding(
            get: { store.selectedLanguageCode },
            set: { code in
                store.send(.selectLanguage(code))
            }
        )
    }

    private func languageOptions() -> [LanguageOption] {
        store.availableLanguages
            .map { LanguageOption(code: $0, label: localizedLanguageName(for: $0)) }
            .sorted { $0.label.localizedCaseInsensitiveCompare($1.label) == .orderedAscending }
    }

    private func localizedLanguageName(for code: String) -> String {
        Locale.current.localizedString(forLanguageCode: code) ?? code
    }
}

// MARK: - Inline payload settings

private struct ServerBackedPayloadSettingsView: View {
    var store: StoreOf<ServerBackedSetupFeature>

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Payload limit")
                Spacer()
                Text("\(store.payloadLimitSlider) KiB")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                HelpButton(accessibilityLabel: "Payload limit help") {
                    Text(
                        "Limits how much data Valdis sends in one message to your Mac. If the connection drops during large transfers (e.g. after loading a long chat), lower this value."
                    )
                }
            }

            Slider(
                value: Binding(
                    get: { Double(store.payloadLimitSlider) },
                    set: { store.send(.setPayloadLimitSlider(Int($0.rounded()))) }
                ),
                in: Double(
                    ServerBackedSetupFeature.minPayloadLimitKiB
                )...Double(ServerBackedSetupFeature.maxPayloadLimitKiB),
                step: 10,
                onEditingChanged: { isEditing in
                    if isEditing == false {
                        store.send(.commitPayloadLimitSlider)
                    }
                }
            )
        }
    }
}

// MARK: - Provider selection

extension CapabilitySetupView {
    @ViewBuilder
    fileprivate func providerSelectionSection(providerSnapshots: [ProviderSnapshot]) -> some View {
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
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)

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
        }
    }
}

extension CapabilitySetupView {
    @ViewBuilder
    fileprivate func resourceSection() -> some View {
        switch store.capability {
        case .llm:
            let modeStore = store.scope(state: \.mode, action: \.mode)
            let resourceStore = capabilitySelectionStore.scope(
                state: \.llm,
                action: \.llm
            )
            if store.providerKind == .serverBacked,
                let serverBackedStore = modeStore.scope(state: \.serverBacked, action: \.serverBacked)
            {
                VStack(spacing: 16) {
                    ProviderSettingsSetupView(store: resourceStore)
                    ServerBackedPayloadSettingsView(store: serverBackedStore)
                }
            } else {
                ProviderSettingsSetupView(store: resourceStore)
            }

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
        sessionStateFeatureStore.withState { $0.sessionState(for: store.capability) }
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
            (.tts, _):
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
                "Explore the official guide with models, their memory needs, speed trade-offs, and language support — so you can pick the perfect fit."
            )
            SetupFooterLink(
                title: "OpenAI Whisper – models & languages",
                url: URL(string: "https://github.com/openai/whisper#available-models-and-languages")!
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
                    if let url = URL(
                        string: "x-apple.systempreferences:com.apple.preference.universalaccess?SpokenContent"
                    ) {
                        NSWorkspace.shared.open(url)
                    }
                }
            #endif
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

private struct LanguageOption: Identifiable, Equatable {
    var code: String
    var label: String

    var id: String { code }
}
