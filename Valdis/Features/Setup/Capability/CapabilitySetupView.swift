//
//  CapabilitySetupView.swift
//  Valdis
//
//  Created by OpenAI Assistant on 2025-10-30.
//

import ComposableArchitecture
import SwiftUI

struct CapabilitySetupView: View {
    let store: StoreOf<CapabilitySetupFeature>
    @Binding private var isValid: Bool

    @EnvironmentObject private var selection: SelectionContext
    @EnvironmentObject private var storage: Storage
    @EnvironmentObject private var capabilitySelectionStore: StoreOf<CapabilitySelectionFeature>

    @State private var providerSnapshots: [ProviderSnapshot] = []
    @State private var selectedProviderId: UUID?
    @State private var resourceIsValid: Bool = false

    init(store: StoreOf<CapabilitySetupFeature>, isValid: Binding<Bool> = .constant(true)) {
        self.store = store
        self._isValid = isValid
    }

    var body: some View {
        WithViewStore(store, observe: { $0 }) { viewStore in
            SetupContainerView(title: title(for: viewStore.capability, providerKind: viewStore.providerKind)) {
                Form {
                    Section(header: Text("Provider")) {
                        providerSelectionSection(viewStore: viewStore)
                    }

                    Section(header: Text("Configuration")) {
                        providerSetupSection(viewStore: viewStore)
                    }

                    if viewStore.isProviderValid {
                        Section(header: Text(resourceHeader(for: viewStore.capability))) {
                            resourceSection(viewStore: viewStore)
                        }
                    }
                }
                .styledForm()
                footer(for: viewStore.capability, providerKind: viewStore.providerKind)
            }
            .task(id: selectionIdentity(for: viewStore.capability)) {
                await syncSelection(for: viewStore.capability, viewStore: viewStore)
            }
            .onChange(of: selectedProviderId) { previous, newValue in
                guard let newValue, newValue != previous else { return }
                Task {
                    await applyProviderSelection(instanceId: newValue, viewStore: viewStore)
                }
            }
            .onAppear {
                syncValidity(providerValid: viewStore.isProviderValid, resourceValid: resourceIsValid)
            }
            .onChange(of: viewStore.isProviderValid) { _, newValue in
                syncValidity(providerValid: newValue, resourceValid: resourceIsValid)
            }
        }
    }
}

// MARK: - Provider selection

private extension CapabilitySetupView {
    @ViewBuilder
    func providerSelectionSection(viewStore: ViewStore<CapabilitySetupFeature.State, CapabilitySetupFeature.Action>) -> some View {
        if providerSnapshots.isEmpty {
            Text("No providers configured")
                .foregroundStyle(.secondary)
        } else if providerSnapshots.count == 1, let snapshot = providerSnapshots.first {
            providerSummary(snapshot: snapshot)
        } else {
            Picker("Provider", selection: providerBinding()) {
                ForEach(providerSnapshots) { snapshot in
                    Text(snapshot.displayName)
                        .tag(Optional(snapshot.id))
                }
            }
            .pickerStyle(.menu)

            if let current = providerSnapshots.first(where: { $0.id == selectedProviderId }) {
                providerSummary(snapshot: current)
            }
        }
    }

    func providerSummary(snapshot: ProviderSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(snapshot.displayName)
                .font(.headline)
            Text(snapshot.subtitle)
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }

    func providerBinding() -> Binding<UUID?> {
        Binding(
            get: { selectedProviderId },
            set: { newValue in
                selectedProviderId = newValue
            }
        )
    }
}

// MARK: - Provider setup

private extension CapabilitySetupView {
    @ViewBuilder
    func providerSetupSection(viewStore: ViewStore<CapabilitySetupFeature.State, CapabilitySetupFeature.Action>) -> some View {
        let modeStore = store.scope(state: \.mode, action: \.mode)

        SwitchStore(modeStore) {
            CaseLet(state: /CapabilitySetupFeature.State.Mode.none) { _ in
                Text("Select a provider to configure")
                    .foregroundStyle(.secondary)
            }

            CaseLet(
                state: /CapabilitySetupFeature.State.Mode.ollama,
                action: CapabilitySetupFeature.ModeAction.ollama,
                then: { store in
                    OllamaSetupView(store: store)
                }
            )

            CaseLet(
                state: /CapabilitySetupFeature.State.Mode.serverBacked,
                action: CapabilitySetupFeature.ModeAction.serverBacked,
                then: { store in
                    ServerBackedSetupView(store: store)
                }
            )

            CaseLet(
                state: /CapabilitySetupFeature.State.Mode.apple,
                action: CapabilitySetupFeature.ModeAction.apple,
                then: { store in
                    WithViewStore(store, observe: \.isValid) { innerViewStore in
                        AppleProviderSection(isConfigured: innerViewStore.state)
                    }
                }
            )

            CaseLet(
                state: /CapabilitySetupFeature.State.Mode.whisper,
                action: CapabilitySetupFeature.ModeAction.whisper,
                then: { store in
                    WithViewStore(store, observe: \.isValid) { innerViewStore in
                        WhisperProviderSection(isConfigured: innerViewStore.state)
                    }
                }
            )
        }
    }
}

// MARK: - Resource setup

private extension CapabilitySetupView {
    @ViewBuilder
    func resourceSection(viewStore: ViewStore<CapabilitySetupFeature.State, CapabilitySetupFeature.Action>) -> some View {
        switch viewStore.capability {
        case .llm:
            let resourceStore = capabilitySelectionStore.scope(
                state: \.llm,
                action: \.llm
            )
            WithViewStore(resourceStore, observe: \.isSelectionValid) { selectionViewStore in
                OllamaModelSetupView(store: resourceStore)
                    .environmentObject(selection)
                    .onAppear {
                        syncValidity(providerValid: viewStore.isProviderValid, resourceValid: selectionViewStore.state)
                    }
                    .onChange(of: selectionViewStore.state) { _, newValue in
                        syncValidity(providerValid: viewStore.isProviderValid, resourceValid: newValue)
                    }
                    .onChange(of: viewStore.isProviderValid) { _, newValue in
                        syncValidity(providerValid: newValue, resourceValid: selectionViewStore.state)
                    }
            }

        case .stt:
            let resourceStore = capabilitySelectionStore.scope(
                state: \.stt,
                action: \.stt
            )
            WithViewStore(resourceStore, observe: \.isSelectionValid) { selectionViewStore in
                WhisperSetupView()
                    .environmentObject(selection)
                    .environmentObject(capabilitySelectionStore)
                    .onAppear {
                        syncValidity(providerValid: viewStore.isProviderValid, resourceValid: selectionViewStore.state)
                    }
                    .onChange(of: selectionViewStore.state) { _, newValue in
                        syncValidity(providerValid: viewStore.isProviderValid, resourceValid: newValue)
                    }
                    .onChange(of: viewStore.isProviderValid) { _, newValue in
                        syncValidity(providerValid: newValue, resourceValid: selectionViewStore.state)
                    }
            }

        case .tts:
            let resourceStore = capabilitySelectionStore.scope(
                state: \.tts,
                action: \.tts
            )
            WithViewStore(resourceStore, observe: \.isSelectionValid) { selectionViewStore in
                AppleTTSSetupView()
                    .environmentObject(selection)
                    .environmentObject(capabilitySelectionStore)
                    .onAppear {
                        syncValidity(providerValid: viewStore.isProviderValid, resourceValid: selectionViewStore.state)
                    }
                    .onChange(of: selectionViewStore.state) { _, newValue in
                        syncValidity(providerValid: viewStore.isProviderValid, resourceValid: newValue)
                    }
                    .onChange(of: viewStore.isProviderValid) { _, newValue in
                        syncValidity(providerValid: newValue, resourceValid: selectionViewStore.state)
                    }
            }
        }
    }
}

// MARK: - Helpers

private extension CapabilitySetupView {
    func selectionIdentity(for capability: Capability) -> CapabilitySelectionIdentity {
        CapabilitySelectionIdentity(selection: selection, capability: capability)
    }

    func title(for capability: Capability, providerKind: ProviderKind?) -> String {
        switch (capability, providerKind) {
        case (.llm, .ollama):
            return "Poke your llama"
        case (.llm, .serverBacked):
            return "Connect to your Mac"
        case (.llm, _):
            return "Language model"
        case (.stt, _):
            return "Speech recognition"
        case (.tts, _):
            return "Assistant voice"
        }
    }

    func syncValidity(providerValid: Bool, resourceValid: Bool) {
        resourceIsValid = resourceValid
        let overall = providerValid && resourceValid
        if isValid != overall {
            isValid = overall
        }
    }

    @ViewBuilder
    func footer(for capability: Capability, providerKind: ProviderKind?) -> some View {
        switch (capability, providerKind) {
        case (.llm, .ollama):
            ollamaFooter
        case (.llm, .serverBacked):
            serverBackedFooter
        case (.stt, _):
            whisperFooter
        case (.tts, _):
            appleFooter
        default:
            EmptyView()
        }
    }

    func resourceHeader(for capability: Capability) -> String {
        switch capability {
        case .llm:
            return "Models"
        case .stt:
            return "Model"
        case .tts:
            return "Voice"
        }
    }

    func providerHydration(for capability: Capability) async -> CapabilitySetupFeature.ProviderHydration {
        switch capability {
        case .llm:
            let provider = await MainActor.run { selection.llmProvider }
            guard let provider else { return .none }
            switch provider.providerKind {
            case .ollama:
                let hasSecret = hasStoredSecret(keychainRef: provider.keychainRef)
                return .ollama(
                    .init(
                        instanceId: provider.id,
                        providerKind: provider.providerKind,
                        baseURL: provider.baseURL.nonEmpty ?? OllamaSetupFeature.State.defaultBaseURL,
                        keychainRef: provider.keychainRef,
                        hasStoredSecret: hasSecret
                    )
                )

            case .serverBacked:
                return .serverBacked(
                    .init(
                        instanceId: provider.id,
                        baseURL: provider.baseURL,
                        isPersisted: provider.baseURL.nonEmpty != nil
                    )
                )

            default:
                return .none
            }

        case .stt:
            let providerId = await MainActor.run { selection.sttProvider?.id }
            return .whisper(providerId)

        case .tts:
            let providerId = await MainActor.run { selection.ttsProvider?.id }
            return .apple(providerId)
        }
    }

    func currentProviderId(for capability: Capability) -> UUID? {
        switch capability {
        case .llm:
            return selection.llmProvider?.id
        case .stt:
            return selection.sttProvider?.id
        case .tts:
            return selection.ttsProvider?.id
        }
    }

    func hasStoredSecret(keychainRef: String) -> Bool {
        guard keychainRef.isEmpty == false else { return false }
        let stored = try? SecretRepo.shared.get(for: keychainRef)
        return stored?.isEmpty == false
    }

    func syncSelection(
        for capability: Capability,
        viewStore: ViewStore<CapabilitySetupFeature.State, CapabilitySetupFeature.Action>
    ) async {
        let hydration = await providerHydration(for: capability)
        await MainActor.run {
            viewStore.send(.hydrate(hydration))
            let current = currentProviderId(for: capability)
            if selectedProviderId != current {
                selectedProviderId = current
            }
            let resourceValid = resourceValidity(for: capability)
            syncValidity(providerValid: viewStore.isProviderValid, resourceValid: resourceValid)
        }
        await loadProviderSnapshots(for: capability)
    }

    func loadProviderSnapshots(for capability: Capability) async {
        let instances = await storage.providerInstances.list(capability: capability)
        let snapshots = instances.map { instance in
            ProviderSnapshot(
                id: instance.id,
                capability: instance.capability,
                kind: instance.providerKind,
                label: instance.label.nonEmpty ?? instance.providerKind.rawValue.capitalized,
                baseURL: instance.baseURL
            )
        }
        .sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }

        await MainActor.run {
            providerSnapshots = snapshots
            let current = currentProviderId(for: capability)
            if selectedProviderId != current {
                selectedProviderId = current
            }
        }
    }

    func applyProviderSelection(
        instanceId: UUID,
        viewStore: ViewStore<CapabilitySetupFeature.State, CapabilitySetupFeature.Action>
    ) async {
        guard let snapshot = providerSnapshots.first(where: { $0.id == instanceId }) else { return }
        guard currentProviderId(for: snapshot.capability) != instanceId else { return }

        await storage.applySelection(
            capability: snapshot.capability,
            providerKind: snapshot.kind,
            instanceId: instanceId,
            resourceID: "",
            clearParams: true
        )

        await syncSelection(for: snapshot.capability, viewStore: viewStore)
    }

    var ollamaFooter: some View {
        let appName = AppEnvironment.shared.appName
        return SetupFooterView {
            SetupFooterText("\(appName) needs an OpenAI-compatible API server.")
            SetupFooterText("Today, \(appName) supports Ollama.")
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

    var serverBackedFooter: some View {
        SetupFooterView {
            SetupFooterText(
                "Keep \(AppEnvironment.shared.appName) running on a Mac and expose its server.\nEnter its IP or hostname and port, then tap “Poke”."
            )
        }
    }

    var whisperFooter: some View {
        SetupFooterView {
            SetupFooterText(
                "Explore the official guide with models, their memory needs, speed trade-offs, and language support — so you can pick the perfect fit."
            )
            SetupFooterLink(
                title: "OpenAI Whisper – models & languages",
                url: URL(string: "https://github.com/openai/whisper#available-models-and-languages")!
            )
        }
    }

    var appleFooter: some View {
        SetupFooterView {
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

    func resourceValidity(for capability: Capability) -> Bool {
        switch capability {
        case .llm:
            let store = capabilitySelectionStore.scope(
                state: \.llm,
                action: \.llm
            )
            return ViewStore(store, observe: \.isSelectionValid).state
        case .stt:
            let store = capabilitySelectionStore.scope(
                state: \.stt,
                action: \.stt
            )
            return ViewStore(store, observe: \.isSelectionValid).state
        case .tts:
            let store = capabilitySelectionStore.scope(
                state: \.tts,
                action: \.tts
            )
            return ViewStore(store, observe: \.isSelectionValid).state
        }
    }
}

// MARK: - Supporting types

private struct ProviderSnapshot: Identifiable, Equatable {
    var id: UUID
    var capability: Capability
    var kind: ProviderKind
    var label: String
    var baseURL: String

    var displayName: String { label }

    var subtitle: String {
        switch kind {
        case .ollama, .serverBacked:
            return baseURL.nonEmpty ?? "No endpoint configured"
        default:
            return kind.rawValue.capitalized
        }
    }
}

private struct CapabilitySelectionIdentity: Equatable {
    var providerId: UUID?
    var updatedAt: Date?

    init(selection: SelectionContext, capability: Capability) {
        switch capability {
        case .llm:
            providerId = selection.llmProvider?.id
            updatedAt = selection.llmProvider?.updatedAt
        case .stt:
            providerId = selection.sttProvider?.id
            updatedAt = selection.sttProvider?.updatedAt
        case .tts:
            providerId = selection.ttsProvider?.id
            updatedAt = selection.ttsProvider?.updatedAt
        }
    }
}

private struct AppleProviderSection: View {
    var isConfigured: Bool

    var body: some View {
        if isConfigured {
            Text("Apple Speech is ready")
        } else {
            Text("No Apple TTS provider found")
                .foregroundStyle(.secondary)
        }
    }
}

private struct WhisperProviderSection: View {
    var isConfigured: Bool

    var body: some View {
        if isConfigured {
            Text("Whisper is ready")
        } else {
            Text("No Whisper provider found")
                .foregroundStyle(.secondary)
        }
    }
}
