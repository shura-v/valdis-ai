//
//  TTSSetupView.swift
//  Valdis
//
//  Created by Alexander Vlasov on 14. 8. 2025..
//
import SwiftUI

struct TTSSetupView: SetupStepView {
    @EnvironmentObject private var deps: AppDependencies
    @Binding var isValid: Bool

    init(isValid: Binding<Bool>) {
        self._isValid = isValid
    }

    var body: some View {
        switch (deps.settings.ttsKind) {
            case .apple:
                AppleTTSSetupView(isValid: self._isValid)
        }
    }
}
