//
//  PromptTokensControl.swift
//  Valdis
//
//  Created by OpenAI Assistant on 2026-01-07.
//

import SwiftUI

struct PromptTokensControl: View {
    @Binding var value: Int
    var min: Int
    var max: Int
    var step: Int
    var isEnabled: Bool = true
    var onEditingChanged: ((Bool) -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                HStack(spacing: 6) {
                    Text("Max prompt tokens")
                    HelpButton {
                        Text("Caps how many tokens of instructions and history we send with each request.")
                        Text("Higher values keep more context but may be slower or cost more.")
                    }
                }

                Spacer()

                Text(kDisplay(for: value))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }

            Slider(
                value: Binding(
                    get: { Double(value) },
                    set: { value = Int($0) }
                ),
                in: Double(min)...Double(max),
                step: Double(step),
                onEditingChanged: { editing in
                    onEditingChanged?(editing)
                }
            )
            .disabled(!isEnabled)
        }
    }
}

func kDisplay(for tokens: Int) -> String {
    if tokens < 10_000 { return "\(tokens)" }
    return "\(tokens / 1_000)k"
}
