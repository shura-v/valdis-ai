//
//  LLMSetupView.swift
//  Valdis
//
//  Created by OpenAI Assistant on 2025-10-26.
//

import SwiftUI

struct LLMSetupView: View {
    @State private var providerIsValid: Bool = false
    @State private var modelIsValid: Bool = false

    @Binding private var isValid: Bool

    init(isValid: Binding<Bool> = .constant(true)) {
        self._isValid = isValid
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 24) {
                LLMProviderSetupView(isValid: $providerIsValid)
                    .fixedSize(horizontal: false, vertical: true)

                if providerIsValid {
                    LLMModelSetupView(isValid: $modelIsValid)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 0)
            }
            .padding(.horizontal)
            .padding(.bottom, 24)
        }
        .onAppear(perform: syncValidity)
        .onChange(of: providerIsValid) { _, _ in
            if providerIsValid == false {
                modelIsValid = false
            }
            syncValidity()
        }
        .onChange(of: modelIsValid) { _, _ in
            syncValidity()
        }
    }

    private func syncValidity() {
        let overall = providerIsValid && modelIsValid
        if isValid != overall {
            isValid = overall
        }
    }
}

#Preview {
    LLMSetupView()
}
