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
    @State private var isBootstrapping: Bool = false

    init(isValid: Binding<Bool> = .constant(true)) {
        self._isValid = isValid
    }

    var body: some View {
        Group {
            if let kind = selection.stt?.providerKind {
                switch kind {
                case .whisper:
                    WhisperSetupView(isValid: $isValid)
                default:
                    Text("Unsupported STT provider: \(kind.rawValue)").foregroundColor(.red)
                }
            } else {
                VStack(spacing: 12) {
                    ProgressView()
                    Text("Preparing your first STT provider…").foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: selection.stt?.providerKind) {
            /// First launch — create default instance once

            guard selection.stt == nil, !isBootstrapping else { return }
            isBootstrapping = true
            defer { isBootstrapping = false }

            let inst = deps.providerInstances.create(
                capability: .stt,
                providerKind: .whisper,
                baseURL: "",
                secret: ""
            )
            deps.applySelection(
                capability: .stt,
                providerKind: .whisper,
                instanceId: inst.id
            )
        }
    }
}
