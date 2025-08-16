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
    @EnvironmentObject private var deps: AppDependencies

    @State private var vm = AppleTTSSetupVM()
    @Binding var isValid: Bool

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
            // MARK: - Language Selection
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

            // MARK: - Voice Selection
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
                    ForEach(vm.voicesForSelectedLanguage, id: \.identifier) {
                        v in
                        Text(v.name).tag(v.identifier)
                    }
                }
                .pickerStyle(.menu)
            }

            Button("Refresh Voices") {
                vm.refreshVoices()
            }
        }
        .onChange(of: vm.selectedLanguage) {
            isValid = vm.formValid
        }
        .onChange(of: vm.selectedVoiceID) {
            isValid = vm.formValid
        }
        .task {
            vm.attach(deps: deps)
            
            DispatchQueue.main.async {
                vm.loadInitial()
                isValid = vm.formValid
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
