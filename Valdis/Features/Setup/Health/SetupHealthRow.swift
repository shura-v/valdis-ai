//
//  SetupHealthRow.swift
//  Valdis
//
//  Created by Alexander Vlasov on 21. 8. 2025..
//

import SwiftUI

struct SetupHealthRow: View {
    @EnvironmentObject private var healthCheck: SetupHealthCheck
    let step: SetupStep

    var body: some View {
        let valid = !healthCheck.invalidSteps.contains(step)
        HStack(spacing: 12) {
            Image(systemName: valid ? "checkmark.circle.fill" : "xmark.octagon.fill")
                .foregroundStyle(valid ? .green : .red)
            Label(titleFor(step), systemImage: iconFor(step))
                .labelStyle(.titleAndIcon)
            Spacer()
        }
        .font(.title3)
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(titleFor(step)) \(valid ? "OK" : "Not OK")")
    }

    private func titleFor(_ step: SetupStep) -> String {
        switch step {
        case .provider: return "LLM Provider"
        case .model:    return "Model"
        case .stt:      return "Speech recognition"
        case .tts:      return "Text to speech"
        }
    }

    private func iconFor(_ step: SetupStep) -> String {
        switch step {
        case .provider: return "compass.drawing"
        case .model:    return "brain.fill"
        case .stt:      return "mic.fill"       // or "waveform"
        case .tts:      return "mouth.fill"
        }
    }
}
