//
//  CapabilitySetupView.swift
//  Valdis
//
//  Created by OpenAI Assistant on 2025-10-30.
//

import ComposableArchitecture
import Dependencies
import SwiftUI

struct CapabilitySetupView: View {
    private let store: StoreOf<CapabilitySetupFeature>
    private let sessionObserver: StoreOf<CapabilitySetupViewFeature>
    @Binding private var isValid: Bool

    @EnvironmentObject private var appSettingsStore: StoreOf<AppSettingsFeature>
    @EnvironmentObject private var capabilitySelectionStore: StoreOf<CapabilitySelectionFeature>
    @State private var resourceIsValid: Bool = false
    @State private var sessionStateTask: Task<Void, Never>?
    @State private var providerTask: Task<Void, Never>?

    init(store: StoreOf<CapabilitySetupFeature>, isValid: Binding<Bool> = .constant(true)) {
        self.store = store
        self._isValid = isValid
        let dependencies = DependencyValues._current
        self.sessionObserver = Store(
            initialState: CapabilitySetupViewFeature.State(capability: store.capability)
        ) {
            CapabilitySetupViewFeature()
        } withDependencies: {
            $0 = dependencies
        }
    }

    var body: some View {
        SetupContainerView(title: title(for: store.capability, providerKind: store.providerKind)) {
            Form {
                Section {
                    providerSelectionSection
                }

                Section(header: Text("Configuration")) {
                    providerSetupSection
                }

                if store.isProviderValid {
                    Section(header: Text(resourceHeader(for: store.capability, providerKind: store.providerKind))) {
                        resourceSection()
                    }
                }
            }
            .padding(.top, 4)
            .styledForm()
            footer(for: store.capability, providerKind: store.providerKind)
        }
        .onAppear {
            syncValidity(providerValid: store.isProviderValid, resourceValid: resourceIsValid)
        }
        .onChange(of: store.isProviderValid) { _, newValue in
            syncValidity(providerValid: newValue, resourceValid: resourceIsValid)
        }
        .task {
            await sessionObserver.send(.task).finish()
        }
        .onChange(of: sessionObserver.latestSessionState) { _, newValue in
            sessionStateTask?.cancel()
            sessionStateTask = Task {
                await handleTask(for: store.capability, sessionState: newValue)
            }
        }
        .onDisappear {
            sessionStateTask?.cancel()
            providerTask?.cancel()
        }
    }
}

// MARK: - Provider selection

extension CapabilitySetupView {
    @ViewBuilder
    fileprivate var providerSelectionSection: some View {
        if store.providerSnapshots.isEmpty {
            Text("No providers configured")
                .foregroundStyle(.secondary)
        } else {
            Picker("Provider", selection: providerBinding()) {
                ForEach(store.providerSnapshots) { snapshot in
                    Text(snapshot.displayName)
                        .tag(Optional(snapshot.id))
                }
            }
            .pickerStyle(.menu)

//            if let current = store.providerSnapshots.first(where: { $0.id == store.selectedProviderId }) {
//                providerSummary(snapshot: current)
//            }

            if let conflictMessage = providerConflictMessage {
                Label(conflictMessage, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
            }
        }
    }

    fileprivate func providerSummary(snapshot: ProviderSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(snapshot.displayName)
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
    var providerSetupSection: some View {
        let modeStore = store.scope(state: \.mode, action: \.mode)

        switch modeStore.state {
        case .idle:
            VStack {
                ContentUnavailableView("Select a provider", systemImage: "wand.and.stars")
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)

        case .ollama:
            if let providerStore = modeStore.scope(state: \.ollama, action: \.ollama) {
                OllamaSetupView(store: providerStore)
            }

        case .serverBacked:
            if let providerStore = modeStore.scope(state: \.serverBacked, action: \.serverBacked) {
                ServerBackedSetupView(store: providerStore)
            }

        case .apple:
            if let providerStore = modeStore.scope(state: \.apple, action: \.apple) {
                AppleProviderSection(isConfigured: providerStore.state.isValid)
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
            let resourceStore = capabilitySelectionStore.scope(
                state: \.llm,
                action: \.llm
            )
            OllamaModelSetupView(store: resourceStore)
                .resourceValiditySync(
                    providerStore: store,
                    resourceStore: resourceStore,
                    resourceValidity: \.isSelectionValid,
                    sync: syncValidity
                )

        case .stt:
            let resourceStore = capabilitySelectionStore.scope(
                state: \.stt,
                action: \.stt
            )
            WhisperSetupView(store: resourceStore)
                .resourceValiditySync(
                    providerStore: store,
                    resourceStore: resourceStore,
                    resourceValidity: \.isSelectionValid,
                    sync: syncValidity
                )

        case .tts:
            let resourceStore = capabilitySelectionStore.scope(
                state: \.tts,
                action: \.tts
            )
            AppleTTSSetupView(store: resourceStore)
                .resourceValiditySync(
                    providerStore: store,
                    resourceStore: resourceStore,
                    resourceValidity: \.isSelectionValid,
                    sync: syncValidity
                )
        case .history:
            EmptyView()
        }
    }
}

// MARK: - Helpers

extension CapabilitySetupView {
    private var providerConflictMessage: String? {
        guard store.capability == .llm else { return nil }
        guard appSettingsStore.isLocalRealtimeServerEnabled else { return nil }
        guard let selectedId = store.selectedProviderId,
              let snapshot = store.providerSnapshots.first(where: { $0.id == selectedId }),
              snapshot.kind == .serverBacked
        else {
            return nil
        }
        return CapabilitySetupFeature.State.serverBackedConflictMessage
    }

    fileprivate func title(for capability: Capability, providerKind: ProviderKind?) -> String {
        switch (capability, providerKind) {
        case (.llm, .ollama):
            return "Poke your llama"
        case (.llm, .serverBacked):
            return "Connect to your Mac"
        case (.llm, _):
            return "Language model"
        case (.stt, _):
            return "Teach it to listen"
        case (.tts, _):
            return "Give it a voice"
        case (.history, _):
            return "Conversation history"
        }
    }

    fileprivate func syncValidity(providerValid: Bool, resourceValid: Bool) {
        resourceIsValid = resourceValid
        let overall = providerValid && resourceValid
        if isValid != overall {
            isValid = overall
        }
    }

    @ViewBuilder
    fileprivate func footer(for capability: Capability, providerKind: ProviderKind?) -> some View {
        switch (capability, providerKind) {
        case (.llm, .ollama):
            ollamaFooter
        case (.llm, .serverBacked):
            serverBackedFooter
        case (.stt, _):
            whisperFooter
        case (.tts, _):
            appleFooter
        case (.history, _):
            EmptyView()
        default:
            EmptyView()
        }
    }

    fileprivate func resourceHeader(for capability: Capability, providerKind: ProviderKind?) -> String {
        switch capability {
        case .llm:
            switch providerKind {
            case .ollama:
                return "Summon your llama"
            default:
                return ""
            }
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
        case .history:
            return ""
        }
    }

    fileprivate func providerHydration(
        for capability: Capability,
        sessionState: SessionState?
    ) async -> CapabilitySetupFeature.ProviderHydration {
        switch capability {
        case .llm:
            guard let provider = sessionState?.provider else { return .none }
            switch provider.kind {
            case .ollama:
                let hasSecret = hasStoredSecret(keychainRef: provider.keychainRef)
                return .ollama(
                    .init(
                        instanceId: provider.id,
                        providerKind: provider.kind,
                        baseURL: provider.baseURL.nonEmpty ?? OllamaSetupFeature.State.defaultBaseURL,
                        keychainRef: provider.keychainRef,
                        hasStoredSecret: hasSecret,
                        authKind: provider.authKind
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
            return .whisper(sessionState?.provider?.id)

        case .tts:
            return .apple(sessionState?.provider?.id)
        case .history:
            return .none
        }
    }

    fileprivate func hasStoredSecret(keychainRef: String) -> Bool {
        guard keychainRef.isEmpty == false else { return false }
        let stored = try? SecretRepo.shared.get(for: keychainRef)
        return stored?.isEmpty == false
    }

    fileprivate func handleTask(for capability: Capability, sessionState: SessionState?) async {
        let hydration = await providerHydration(for: capability, sessionState: sessionState)
        let currentId = sessionState?.provider?.id

        let payload = CapabilitySetupFeature.TaskPayload(
            capability: capability,
            currentProviderId: currentId,
            hydration: hydration
        )

        await MainActor.run {
            store.send(.task(payload))
            let resourceValid = resourceValidity(for: capability)
            syncValidity(providerValid: store.isProviderValid, resourceValid: resourceValid)
        }
    }

    fileprivate var ollamaFooter: some View {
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

    fileprivate var serverBackedFooter: some View {
        SetupFooterView {
            SetupFooterText(
                "Keep \(AppEnvironment.shared.appName) running on a Mac and expose its server.\nEnter its address, then tap “Poke”."
            )
        }
    }

    fileprivate var whisperFooter: some View {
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

    fileprivate var appleFooter: some View {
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

    fileprivate func resourceValidity(for capability: Capability) -> Bool {
        capabilitySelectionStore.withState { state in
            switch capability {
            case .llm:
                return state.llm.isSelectionValid
            case .stt:
                return state.stt.isSelectionValid
            case .tts:
                return state.tts.isSelectionValid
            case .history:
                return true
            }
        }
    }
}

extension View {
    fileprivate func resourceValiditySync<ResourceState, ResourceAction>(
        providerStore: StoreOf<CapabilitySetupFeature>,
        resourceStore: Store<ResourceState, ResourceAction>,
        resourceValidity: KeyPath<ResourceState, Bool>,
        sync: @escaping (Bool, Bool) -> Void
    ) -> some View where ResourceState: Equatable {
        modifier(
            ResourceValiditySyncModifier(
                providerStore: providerStore,
                resourceStore: resourceStore,
                resourceValidity: resourceValidity,
                sync: sync
            )
        )
    }
}

private struct ResourceValiditySyncModifier<ResourceState, ResourceAction>: ViewModifier
where ResourceState: Equatable {
    let providerStore: StoreOf<CapabilitySetupFeature>
    let resourceStore: Store<ResourceState, ResourceAction>
    let resourceValidity: KeyPath<ResourceState, Bool>
    let sync: (Bool, Bool) -> Void

    func body(content: Content) -> some View {
        content
            .onAppear {
                sync(
                    providerStore.withState(\.isProviderValid),
                    resourceStore.withState { $0[keyPath: resourceValidity] }
                )
            }
            .onReceive(
                providerStore.publisher
                    .map(\.isProviderValid)
                    .removeDuplicates()
            ) { providerValid in
                let resourceValid = resourceStore.withState { $0[keyPath: resourceValidity] }
                sync(providerValid, resourceValid)
            }
            .onReceive(
                resourceStore.publisher
                    .map { $0[keyPath: resourceValidity] }
                    .removeDuplicates()
            ) { resourceValid in
                let providerValid = providerStore.withState(\.isProviderValid)
                sync(providerValid, resourceValid)
            }
    }
}

// MARK: - Supporting types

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
            Text("On-device Whisper is ready")
        } else {
            Text("No Whisper provider found")
                .foregroundStyle(.secondary)
        }
    }
}
