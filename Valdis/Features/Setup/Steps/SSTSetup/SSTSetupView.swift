//
//  SSTSetupView.swift
//  Valdis
//
//  Created by Alexander Vlasov on 13. 8. 2025..
//
import SwiftUI

struct SSTSetupView: View {
    @EnvironmentObject private var deps: AppDependencies
    @Binding var isValid: Bool

    init(isValid: Binding<Bool>) {
        self._isValid = isValid
    }

    var body: some View {
        WhisperSetupView(isValid: self._isValid)
    }
}
