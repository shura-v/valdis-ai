//
//  SetupTabsView.swift
//  Valdis
//
//  Created by Alexander Vlasov on 20. 8. 2025..
//

import SwiftUI

struct SetupTabsView: View {
    @State private var selected: SetupStep = .server
    @EnvironmentObject private var setupPresentation: SetupPresentationController
    @EnvironmentObject private var deps: AppDependencies

    private var availableSteps: [SetupStep] {
        SetupStep.ordered(usingLocalRealtimeServer: deps.settings.isUsingLocalRealtimeServer)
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
        .onChange(of: deps.settings.isUsingLocalRealtimeServer) { _, _ in
            syncSelection()
        }
    }
}

private extension SetupTabsView {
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
                .navigationTitle("Assemble the squad")
        case .provider:
            LLMProviderSetupView()
                .tabItem { Label("Provider", systemImage: "compass.drawing") }
                .navigationTitle("Assemble the squad")
        case .model:
            LLMModelSetupView()
                .tabItem { Label("Model", systemImage: "brain") }
                .navigationTitle("Assemble the squad")
        case .stt:
            STTSetupView()
                .tabItem { Label("STT", systemImage: "waveform") }
                .navigationTitle("Assemble the squad")
        case .tts:
            TTSSetupView()
                .tabItem { Label("TTS", systemImage: "mouth.fill") }
                .navigationTitle("Assemble the squad")
        }
    }

    private func syncSelection() {
        guard let first = availableSteps.first else { return }
        if !availableSteps.contains(selected) {
            selected = first
        }
    }
}
