//
//  AppleTTSSetupView.swift
//  Valdis
//
//  Created by Alexander Vlasov on 14. 8. 2025..
//

import AVFoundation
import Observation
import SwiftUI

struct AppleTTSSetupView: View {
    @EnvironmentObject var deps: AppDependencies
    @EnvironmentObject var selection: SelectionContext

    @Binding var isValid: Bool

    @State private var vm = AppleTTSSetupVM()

    init(isValid: Binding<Bool>) {
        self._isValid = isValid
        self._vm = State(initialValue: AppleTTSSetupVM())
    }

    var body: some View {
        SetupContainerView {
            Text("Assistant voice")
                .font(.largeTitle).bold().padding(.top, 24)

            self.form
            Spacer()
            self.footer
        }
    }

    var form: some View {
        StyledForm {
            languageSelection
            voiceSelection
        }
        .onChange(of: vm.selectedLanguage) { isValid = vm.formValid }
        .onChange(of: vm.selectedVoiceID) { isValid = vm.formValid }
        .task(id: selection.tts?.resourceID) {
            await MainActor.run {
                vm.selectedLanguage = selection.tts?.resourceID
            }
        }
        .task(id: selection.tts?.instanceId) {
            await MainActor.run {
                vm.loadInitial(deps: deps, instanceId: selection.tts?.instanceId)
                isValid = vm.formValid
            }
        }
    }
    
    var languageSelection: some View {
        Picker(
            "Language",
            selection: Binding(
                get: { vm.selectedLanguage ?? "" },
                set: { vm.onSelectLanguage($0.isEmpty ? nil : $0) }
            )
        ) {
            ForEach(vm.availableLanguages, id: \.self) { code in
                Text(vm.localizedName(for: code)).tag(code)
            }
        }
        .pickerStyle(.menu)
    }
    
    var voiceSelection: some View {
        Group {
            if vm.isLoadingVoices {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("Refreshing available voices…")
                        .foregroundStyle(.secondary)
                }
            } else if vm.voicesForSelectedLanguage.isEmpty {
                Text(
                    "No enhanced or premium voices installed for this language. Click below to install. Siri voices are not supported."
                )
                .foregroundStyle(.secondary)
            } else {
                Picker(
                    "Voice",
                    selection: Binding(
                        get: { vm.selectedVoiceID ?? "" },
                        set: { vm.onSelectVoice($0.isEmpty ? nil : $0) }
                    )
                ) {
                    ForEach(vm.voicesForSelectedLanguage, id: \.identifier) { voice in
                        Text(voice.name).tag(voice.identifier)
                    }
                }
                .pickerStyle(.menu)
            }
            
            Button("Refresh Voices") {
                vm.refreshVoices()
            }
        }
    }

    var footer: some View {
        SetupFooterView {
            SetupFooterText(
                "To install or manage voices, go to Settings → Accessibility → **Read & Speak**."
            )

            #if os(macOS)
                Button("Open System Settings") {
                    if let url = URL(
                        string:
                            "x-apple.systempreferences:com.apple.preference.universalaccess?SpokenContent"
                    ) {
                        NSWorkspace.shared.open(url)
                    }
                }
            #endif
        }
    }
}
