//
//  AudioStep.swift
//  Valdis
//
//  Created by Alexander Vlasov on 13. 8. 2025..
//
import SwiftUI

struct AudioStep: SetupStepView {
    @Binding var isValid: Bool
    init(isValid: Binding<Bool>) {
        self._isValid = isValid
    }
    var body: some View {
        StepContainer {
            Text("Setup Audio").font(.largeTitle).bold()
        }
        .onAppear { isValid = true }
    }
}
