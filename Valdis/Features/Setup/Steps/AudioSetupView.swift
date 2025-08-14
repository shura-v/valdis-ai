//
//  AudioSetupView.swift
//  Valdis
//
//  Created by Alexander Vlasov on 13. 8. 2025..
//
import SwiftUI

struct AudioSetupView: SetupStepView {
    @Binding var isValid: Bool
    init(isValid: Binding<Bool>) {
        // не забыть про валидацию
        // валидно:
        // - когда whisper модель скачана (downloaded state)
        // - и когда выбран голос для TTS
        self._isValid = isValid
    }
    var body: some View {
        SetupStepContainer {
            Text("Speech")
                .font(.largeTitle).bold().padding(.top, 24)

            StyledForm {
                self.sttSection
                self.ttsSection
            }

            Spacer()
            self.footer
        }
    }

    var sttSection: some View {
        Section("Speech recognition") {
            VStack {
                Text("Test")
                Button("Download model") {
                    // Download whisper default model (use WhisperService)
                }
            }
        }.frame(alignment: .leading)
    }

    var ttsSection: some View {
        Section("Assistant voice") {
            // тут надо выбрать язык и голос
            // сначала выбираем язык, потом даем выбрать голос, фильтруем доступные для выбранного языка голоса
            // если нет доступных голосов, то показываем кнопку для установки голосов
        }
    }

    var footer: some View {
        SetupStepFooter {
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
