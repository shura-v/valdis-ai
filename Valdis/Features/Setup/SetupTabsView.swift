//
//  SetupTabsView.swift
//  Valdis
//
//  Created by Alexander Vlasov on 20. 8. 2025..
//

import SwiftUI

struct SetupTabsView: View {
    @State private var selected: SetupStep = .server
    @State private var currentIsValid: Bool = false
    @EnvironmentObject private var deps: AppDependencies
    @EnvironmentObject private var router: AppRouter
    @EnvironmentObject private var setupPresentation: SetupPresentationController

    var body: some View {
        VStack(spacing: 0) {
            TabView(selection: $selected) {
                ServerSetupView()
                    .tabItem { Label("Server", systemImage: "macmini.fill") }
                    .tag(SetupStep.server)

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
        .onDisappear {
            setupPresentation.handleDismiss()
        }
    }
}
