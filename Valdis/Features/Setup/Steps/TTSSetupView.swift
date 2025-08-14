//
//  TTSSetupView.swift
//  Valdis
//
//  Created by Alexander Vlasov on 14. 8. 2025..
//
import SwiftUI

struct TTSSetupView: SetupStepView {
    @Binding var isValid: Bool
    init(isValid: Binding<Bool>) {
        self._isValid = isValid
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
            Text("Test")
            Button("Download model") {
                // Download whisper default model (use WhisperService)
            }
        }
    }

    var footer: some View {
        SetupFooterView {
            #if os(macOS)
                Text(
                    "To install or manage voices, open **System Voice** in System Settings."
                )
                .padding(.bottom, 8)

                Button("Open System Settings") {
                    if let url = URL(
                        string:
                            "x-apple.systempreferences:com.apple.preference.universalaccess?SpokenContent"
                    ) {
                        NSWorkspace.shared.open(url)
                    }
                }
            #else
                Text(
                    "To install or manage voices, search **Voices** in System Settings."
                )
            #endif

        }
    }
}
