//
//  OutputTokensControl.swift
//  Valdis
//
//  Created by OpenAI Assistant on 2026-01-08.
//

import SwiftUI

struct OutputTokensControl: View {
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
                    Text("Max response length")
                    HelpButton {
                        Text("Caps how many tokens the model may generate per reply.")
                        Text("Higher limits allow longer answers but can consume context faster.")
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
            .disabled(!isEnabled || min >= max)
        }
    }
}
