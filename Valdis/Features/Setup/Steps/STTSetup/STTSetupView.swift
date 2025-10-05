//
//  STTSetupView.swift
//  Valdis
//
//  Created by Alexander Vlasov on 13. 8. 2025..
//
import SwiftUI

struct STTSetupView: View {
    @EnvironmentObject var deps: AppDependencies
    @EnvironmentObject var selection: SelectionContext
    @Binding var isValid: Bool

    init(isValid: Binding<Bool> = .constant(true)) {
        self._isValid = isValid
    }

    var body: some View {
        Group {
            if let kind = selection.sttProvider?.providerKind {
                switch kind {
                case .whisper:
                    WhisperSetupView(isValid: $isValid)
                default:
                    Text("Unsupported STT provider: \(kind.rawValue)").foregroundColor(.red)
                }
            } else {
                Text("No STT provider selected").foregroundColor(.gray)
            }
        }
    }
}
