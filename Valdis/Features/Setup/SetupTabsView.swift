//
//  SetupTabsView.swift
//  Valdis
//
//  Created by Alexander Vlasov on 20. 8. 2025..
//

import ComposableArchitecture
import Dependencies
import SwiftUI

struct SetupTabsView: View {
    private let store: StoreOf<SetupTabsFeature>
    @EnvironmentObject private var setupPresentation: SetupPresentationController
    @EnvironmentObject private var capabilitySetupStores: CapabilitySetupStores
    @ObservedObject private var appSettingsStore: StoreOf<AppSettingsFeature>

    private var availableSteps: [SetupStep] {
        SetupStep.ordered()
    }

    init(store: StoreOf<SetupTabsFeature>, appSettingsStore: StoreOf<AppSettingsFeature>) {
        self.store = store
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
            .animation(.easeInOut(duration: 0.2), value: store.selectedStep)
        }
        #if os(macOS)
            .frame(minWidth: 600, minHeight: 400)
        #endif
        .setupDisplayContext(.settings)
        .onDisappear {
            setupPresentation.handleDismiss()
        }
        .onAppear {
            store.send(.refreshPreferredStep)
        }
        .onChange(of: appSettingsStore.isLocalRealtimeServerEnabled) { _, _ in
            store.send(.refreshPreferredStep)
        }
        .task {
            await store.send(.task).finish()
        }
    }
}

extension SetupTabsView {
    private var selectionBinding: Binding<SetupStep> {
        Binding(
            get: {
                let steps = availableSteps
                guard let first = steps.first else { return store.selectedStep }
                if steps.contains(store.selectedStep) {
                    return store.selectedStep
                }
                return first
            },
            set: { newValue in
                store.send(.setSelected(newValue))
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
            CapabilitySetupView(
                store: capabilitySetupStores.llm,
                sessionObserver: capabilitySetupStores.llmObserver
            )
                .environmentObject(appSettingsStore)
                .tabItem { Label("LLM", systemImage: "brain") }
                .setupTitle()
        case .stt:
            CapabilitySetupView(
                store: capabilitySetupStores.stt,
                sessionObserver: capabilitySetupStores.sttObserver
            )
                .environmentObject(appSettingsStore)
                .tabItem { Label("STT", systemImage: "waveform") }
                .setupTitle()
        case .tts:
            CapabilitySetupView(
                store: capabilitySetupStores.tts,
                sessionObserver: capabilitySetupStores.ttsObserver
            )
                .environmentObject(appSettingsStore)
                .tabItem { Label("TTS", systemImage: "mouth.fill") }
                .setupTitle()
        }
    }
}

extension View {
    func setupTitle() -> some View {
        self
            .navigationTitle("Assemble the squad")
    }
}
