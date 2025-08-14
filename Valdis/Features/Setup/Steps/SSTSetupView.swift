//
//  SSTSetupView.swift
//  Valdis
//
//  Created by Alexander Vlasov on 13. 8. 2025..
//
import SwiftUI

struct SSTSetupView: SetupStepView {
    @Binding var isValid: Bool
    init(isValid: Binding<Bool>) {
        // не забыть про валидацию
        // валидно:
        // - когда whisper модель скачана (downloaded state)
        // - и когда выбран голос для TTS
        self._isValid = isValid
    }

    var body: some View {
        SetupContainerView {
            Text("Speech recognition")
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
        }
    }
}
