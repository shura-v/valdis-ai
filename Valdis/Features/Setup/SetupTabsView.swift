//
//  SetupTabsView.swift
//  Valdis
//
//  Created by Alexander Vlasov on 20. 8. 2025..
//

import ComposableArchitecture
import SwiftUI
import ComposableArchitecture

struct SetupTabsView: View {
    @State private var selected: SetupStep = .server
    @EnvironmentObject private var setupPresentation: SetupPresentationController
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var llmSetupStore: StoreOf<CapabilitySetupFeature>
    @EnvironmentObject private var sttSetupStore: StoreOf<CapabilitySetupFeature>
    @EnvironmentObject private var ttsSetupStore: StoreOf<CapabilitySetupFeature>

    private var availableSteps: [SetupStep] {
        SetupStep.ordered(usingLocalRealtimeServer: settings.isUsingLocalRealtimeServer)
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
        .onChange(of: settings.isUsingLocalRealtimeServer) { _, _ in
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
            ServerSetupView()
                .tabItem { Label("Server", systemImage: "macmini.fill") }
                .setupTitle()
        case .llm:
            CapabilitySetupView(store: llmSetupStore)
                .tabItem { Label("LLM", systemImage: "brain") }
                .setupTitle()
        case .stt:
            CapabilitySetupView(store: sttSetupStore)
                .tabItem { Label("STT", systemImage: "waveform") }
                .setupTitle()
        case .tts:
            CapabilitySetupView(store: ttsSetupStore)
                .tabItem { Label("TTS", systemImage: "mouth.fill") }
                .setupTitle()
        }
    }

    private func syncSelection() {
        guard let first = availableSteps.first else { return }
        if !availableSteps.contains(selected) {
            selected = first
        }
    }
}

extension View {
    func setupTitle() -> some View {
        self
            .navigationTitle("Assemble the squad")
    }
}
