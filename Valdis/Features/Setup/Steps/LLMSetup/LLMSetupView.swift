//
//  LLMSetupView.swift
//  Valdis
//
//  Created by Alexander Vlasov on 12. 8. 2025..
//

import Observation
import SwiftUI

struct LLMSetupView: View {
    @Binding var isValid: Bool

    init(isValid: Binding<Bool>) {
        self._isValid = isValid
    }

    var body: some View {
        OllamaSetupView(isValid: self._isValid)
    }
}
