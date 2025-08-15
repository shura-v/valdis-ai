//
//  SSTSetupView.swift
//  Valdis
//
//  Created by Alexander Vlasov on 13. 8. 2025..
//
import SwiftUI

struct SSTSetupView: SetupStepView {
    @EnvironmentObject private var deps: AppDependencies
    @Binding var isValid: Bool

    init(isValid: Binding<Bool>) {
        self._isValid = isValid
    }

    var body: some View {
        switch (deps.settings.sttKind) {
            case .whisper:
                WhisperSetupView(isValid: self._isValid)
        }
    }
}
