//
//  TemperatureControl.swift
//  Valdis
//
//

import SwiftUI

struct TemperatureControl: View {
    @Binding var value: Double
    var min: Double
    var max: Double
    var step: Double
    var isEnabled: Bool = true
    var onEditingChanged: ((Bool) -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                HStack(spacing: 6) {
                    Text("Temperature")
                    HelpButton {
                        Text("Controls randomness of model outputs.")
                        Text("Lower values are more deterministic; higher values are more diverse.")
                    }
                }

                Spacer()

                Text(temperatureDisplay(value))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }

            Slider(
                value: $value,
                in: min...max,
                step: step,
                onEditingChanged: { editing in
                    onEditingChanged?(editing)
                }
            )
            .disabled(!isEnabled || min >= max)
        }
    }

    private func temperatureDisplay(_ value: Double) -> String {
        String(format: "%.1f", value)
    }
}
