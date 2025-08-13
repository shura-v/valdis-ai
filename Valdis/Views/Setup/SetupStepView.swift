//
//  SetupStepView.swift
//  Valdis
//
//  Created by Alexander Vlasov on 12. 8. 2025..
//


import SwiftUI

struct SetupStepView<Content: View>: View {
    let onBack: (() -> Void)?
    let onContinue: (() -> Void)?
    let content: Content

    init(
        onBack: (() -> Void)? = nil,
        onContinue: (() -> Void)? = nil,
        @ViewBuilder content: () -> Content
    ) {
        self.onBack = onBack
        self.onContinue = onContinue
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .center, spacing: 16) {
            content
                .frame(maxWidth: 580, alignment: .center)

            Spacer()

            HStack {
                if let onBack = onBack {
                    Button("Back") { onBack() }
                }
                Spacer()
                if let onContinue = onContinue {
                    Button("Continue") { onContinue() }
                        .buttonStyle(.borderedProminent)
                }
            }
        }
        .padding()
        .navigationBarBackButtonHidden(true)
    }
}

#Preview {
    SetupStepView(onBack: {}, onContinue: {}) {
        Text("Step content here")
    }
}
