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
    @State private var isBootstrapping: Bool = false

    init(isValid: Binding<Bool> = .constant(true)) {
        self._isValid = isValid
    }

    var body: some View {
        Group {
            if let kind = selection.tts?.providerKind {
                switch kind {
                case .apple:
                    AppleTTSSetupView(isValid: $isValid)
                default:
                    Text("Unsupported TTS provider: \(kind.rawValue)").foregroundColor(.red)
                }
            } else {
                VStack(spacing: 12) {
                    ProgressView()
                    Text("Preparing your first TTS provider…").foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: selection.tts?.providerKind) {
            /// First launch — create default instance once

            guard selection.tts == nil, !isBootstrapping else { return }
            isBootstrapping = true
            defer { isBootstrapping = false }

            let inst = deps.providerInstances.create(
                capability: .tts,
                providerKind: .apple,
                baseURL: "",
                secret: ""
            )
            deps.applySelection(
                capability: .tts,
                providerKind: .apple,
                instanceId: inst.id
            )
        }
    }
}
