//
//  SetupTabsView.swift
//  Valdis
//
//  Created by Alexander Vlasov on 20. 8. 2025..
//

import SwiftUI

// MARK: - Tabbed variant of Initial Setup (no arrow buttons)

struct SetupTabsView: View {
    @State private var selected: SetupStep = .provider
    @State private var currentIsValid: Bool = false
    @EnvironmentObject private var deps: AppDependencies
    @EnvironmentObject private var router: AppRouter

    /// If true, shows a "Finish" button in the toolbar to complete setup (useful in onboarding).
    var showFinishButton: Bool = false

    var body: some View {
        VStack(spacing: 0) {
            TabView(selection: $selected) {
                LLMProviderSetupView()
                    .tabItem { Label("Provider", systemImage: "compass.drawing") }
                    .tag(SetupStep.provider)

                LLMModelSetupView()
                    .tabItem { Label("Model", systemImage: "brain") }
                    .tag(SetupStep.model)

                STTSetupView()
                    .tabItem { Label("STT", systemImage: "waveform") }
                    .tag(SetupStep.stt)

                TTSSetupView()
                    .tabItem { Label("TTS", systemImage: "mouth.fill") }
                    .tag(SetupStep.tts)
            }
            .tabViewStyle(.automatic)
            .animation(.easeInOut(duration: 0.2), value: selected)
        }
        #if os(macOS)
            .navigationTitle("Assemble the squad")
            .frame(minWidth: 600, minHeight: 400)
        #endif
        .toolbar {
            #if os(macOS)
                ToolbarItem(placement: .primaryAction) {
                    if showFinishButton {
                        Button("Finish") {
                            deps.settings.isInitialSetupComplete = true
                            router.toMain()
                        }
                        .keyboardShortcut(.defaultAction)
                    }
                }
            #else
                ToolbarItem(placement: .navigationBarTrailing) {
                    if showFinishButton {
                        Button("Finish") {
                            deps.settings.isInitialSetupComplete = true
                            router.toMain()
                        }
                        .keyboardShortcut(.defaultAction)
                    }
                }
            #endif
        }
    }
}
