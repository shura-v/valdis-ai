//
//  AudioSetupView.swift
//  Valdis
//
//  Created by Alexander Vlasov on 12. 8. 2025..
//


import SwiftUI

struct AudioSetupView: View {
    let onBack: () -> Void
    let onContinue: () -> Void

    var body: some View {
        SetupStepView(
            onBack: onBack,
            onContinue: onContinue
        ) {
            Text("Audio Setup")
                .font(.headline)
        }
    }
}

#Preview { AudioSetupView(onBack: {}, onContinue: {}) }
