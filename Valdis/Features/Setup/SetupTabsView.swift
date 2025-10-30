//
//  SetupTabsView.swift
//  Valdis
//
//  Created by Alexander Vlasov on 20. 8. 2025..
//

import ComposableArchitecture
import SwiftUI

struct SetupTabsView: View {
    @State private var selected: SetupStep = .server
    @EnvironmentObject private var setupPresentation: SetupPresentationController
    @EnvironmentObject private var selection: SelectionContext
    @EnvironmentObject private var capabilitySetupStores: CapabilitySetupStores
    @ObservedObject private var appSettingsStore: StoreOf<AppSettingsFeature>

    private var availableSteps: [SetupStep] {
        SetupStep.ordered()
    }

    init(appSettingsStore: StoreOf<AppSettingsFeature>) {
        self._appSettingsStore = ObservedObject(wrappedValue: appSettingsStore)
    }

    var body: some View {
        VStack(spacing: 0) {
            TabView(selection: selectionBinding) {
                ForEach(availableSteps, id: \.self) { step in
                    tab(for: step)
                        .tag(step)
                }
            }
            .tabViewStyle(.automatic)
            .animation(.easeInOut(duration: 0.2), value: selected)
        }
        #if os(macOS)
            .frame(minWidth: 600, minHeight: 400)
        #endif
        .setupDisplayContext(.settings)
        .onDisappear {
            setupPresentation.handleDismiss()
        }
        .onAppear {
            syncSelection()
        }
        .onChange(of: appSettingsStore.isLocalRealtimeServerEnabled) { _, _ in
            syncSelection()
        }
        .onChange(of: selection.llmProvider?.id) { _, _ in
            syncSelection()
        }
        .onChange(of: selection.llm?.resourceID) { _, _ in
            syncSelection()
        }
        .onChange(of: selection.sttProvider?.id) { _, _ in
            syncSelection()
        }
        .onChange(of: selection.ttsProvider?.id) { _, _ in
            syncSelection()
        }
        .onChange(of: selection.stt?.resourceID) { _, _ in
            syncSelection()
        }
        .onChange(of: selection.tts?.resourceID) { _, _ in
            syncSelection()
        }
    }
}

extension SetupTabsView {
    private var selectionBinding: Binding<SetupStep> {
        Binding(
            get: {
                let steps = availableSteps
                guard let first = steps.first else { return selected }
                if steps.contains(selected) {
                    return selected
                }
                return first
            },
            set: { newValue in
                selected = newValue
            }
        )
    }

    @ViewBuilder
    private func tab(for step: SetupStep) -> some View {
        switch step {
        case .server:
            ServerSetupView(settingsStore: appSettingsStore)
                .tabItem { Label("Server", systemImage: "macmini.fill") }
                .setupTitle()
        case .llm:
            CapabilitySetupView(store: capabilitySetupStores.llm)
                .environmentObject(appSettingsStore)
                .tabItem { Label("LLM", systemImage: "brain") }
                .setupTitle()
        case .stt:
            CapabilitySetupView(store: capabilitySetupStores.stt)
                .environmentObject(appSettingsStore)
                .tabItem { Label("STT", systemImage: "waveform") }
                .setupTitle()
        case .tts:
            CapabilitySetupView(store: capabilitySetupStores.tts)
                .environmentObject(appSettingsStore)
                .tabItem { Label("TTS", systemImage: "mouth.fill") }
                .setupTitle()
        }
    }

    @MainActor
    private func syncSelection() {
        let steps = availableSteps
        guard let first = steps.first else { return }

        let fallback = steps.contains(selected) ? selected : first
        let status = SelectionStatus(selection: selection)
        let target = Self.preferredStep(for: steps, status: status, fallback: fallback)

        if selected != target {
            selected = target
        }
    }
}

extension SetupTabsView {
    struct SelectionStatus: Equatable {
        var hasLLMProvider: Bool
        var hasLLMResource: Bool
        var hasSTTProvider: Bool
        var hasTTSProvider: Bool

        @MainActor
        init(selection: SelectionContext) {
            self.init(
                hasLLMProvider: selection.llmProvider != nil,
                hasLLMResource: selection.llm?.resourceID.nonEmpty != nil,
                hasSTTProvider: selection.sttProvider != nil,
                hasTTSProvider: selection.ttsProvider != nil
            )
        }

        init(
            hasLLMProvider: Bool,
            hasLLMResource: Bool,
            hasSTTProvider: Bool,
            hasTTSProvider: Bool
        ) {
            self.hasLLMProvider = hasLLMProvider
            self.hasLLMResource = hasLLMResource
            self.hasSTTProvider = hasSTTProvider
            self.hasTTSProvider = hasTTSProvider
        }
    }

    static func preferredStep(
        for steps: [SetupStep],
        status: SelectionStatus,
        fallback: SetupStep
    ) -> SetupStep {
        if steps.contains(.llm) {
            if status.hasLLMProvider == false || status.hasLLMResource == false {
                return .llm
            }
        }

        if steps.contains(.stt) && status.hasSTTProvider == false {
            return .stt
        }

        if steps.contains(.tts) && status.hasTTSProvider == false {
            return .tts
        }

        if steps.contains(fallback) {
            return fallback
        }

        return steps.first ?? fallback
    }
}

extension View {
    func setupTitle() -> some View {
        self
            .navigationTitle("Assemble the squad")
    }
}
