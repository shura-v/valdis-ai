//
//  STTSetupView.swift
//  Valdis
//
//  Created by Alexander Vlasov on 13. 8. 2025..
//

import ComposableArchitecture
import SwiftUI

struct STTSetupView: View {
    @EnvironmentObject var selection: SelectionContext
    @EnvironmentObject private var capabilitySelectionStore: StoreOf<CapabilitySelectionFeature>
    @Binding var isValid: Bool

    init(isValid: Binding<Bool> = .constant(true)) {
        self._isValid = isValid
    }

    var body: some View {
        WithViewStore(
            capabilitySelectionStore.scope(state: \.stt, action: \.stt),
            observe: { $0 }
        ) { viewStore in
            Group {
                if let kind = selection.sttProvider?.providerKind {
                    switch kind {
                    case .whisper:
                        WhisperSetupView()
                    default:
                        Text("Unsupported STT provider: \(kind.rawValue)").foregroundColor(.red)
                    }
                } else {
                    Text("No STT provider selected").foregroundColor(.gray)
                }
            }
            .onAppear { isValid = viewStore.isSelectionValid }
            .onChange(of: viewStore.isSelectionValid) { _, newValue in
                isValid = newValue
            }
        }
    }
}
