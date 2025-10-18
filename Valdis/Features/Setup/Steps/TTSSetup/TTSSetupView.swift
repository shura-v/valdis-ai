//
//  TTSSetupView.swift
//  Valdis
//
//  Created by Alexander Vlasov on 14. 8. 2025..
//
import SwiftUI

struct TTSSetupView: View {
    @EnvironmentObject var deps: AppDependencies
    @EnvironmentObject var selection: SelectionContext
    @Binding var isValid: Bool

    init(isValid: Binding<Bool> = .constant(true)) {
        self._isValid = isValid
    }

    var body: some View {
        Group {
            if let kind = selection.ttsProvider?.providerKind {
                switch kind {
                case .apple:
                    AppleTTSSetupView(deps: deps, isValid: $isValid)
                default:
                    Text("Unsupported TTS provider: \(kind.rawValue)").foregroundColor(.red)
                }
            } else {
                Text("No TTS provider selected").foregroundColor(.gray)
            }
        }
    }
}
