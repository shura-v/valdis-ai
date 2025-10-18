//
//  TTSSetupView.swift
//  Valdis
//
//  Created by Alexander Vlasov on 14. 8. 2025..
//
import ComposableArchitecture
import SwiftUI

struct TTSSetupView: View {
    @EnvironmentObject var selection: SelectionContext
    @EnvironmentObject private var capabilitySelectionStore: StoreOf<CapabilitySelectionFeature>
    @Binding var isValid: Bool

    init(isValid: Binding<Bool> = .constant(true)) {
        self._isValid = isValid
    }

    var body: some View {
        WithViewStore(
            capabilitySelectionStore.scope(state: \.tts, action: CapabilitySelectionFeature.Action.tts),
            observe: { $0 }
        ) { viewStore in
            Group {
                if let kind = selection.ttsProvider?.providerKind {
                    switch kind {
                    case .apple:
                        AppleTTSSetupView()
                    default:
                        Text("Unsupported TTS provider: \(kind.rawValue)").foregroundColor(.red)
                    }
                } else {
                    Text("No TTS provider selected").foregroundColor(.gray)
                }
            }
            .onAppear { isValid = viewStore.isSelectionValid }
            .onChange(of: viewStore.isSelectionValid) {
                isValid = viewStore.isSelectionValid
            }
        }
    }
}
