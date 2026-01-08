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

    @State private var showingHelp = false
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    var helpContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Caps how many tokens the model may generate per reply.")
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)

            Text("Higher limits allow longer answers but can consume context faster.")
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        #if os(macOS)
            .frame(maxWidth: 280)
        #endif
        .padding(16)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                HStack(spacing: 6) {
                    Text("Max response length")
                    Button {
                        showingHelp.toggle()
                    } label: {
                        Image(systemName: "questionmark.circle.fill")
                            .foregroundStyle(.secondary)
                            .accessibilityLabel("Help")
                    }
                    .buttonStyle(.plain)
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
        .sheet(
            isPresented: Binding(
                get: { showingHelp && horizontalSizeClass == .compact },
                set: { if !$0 { showingHelp = false } }
            )
        ) {
            helpContent
                .presentationDetents([.height(180)])
                .presentationDragIndicator(.visible)
        }
        .popover(
            isPresented: Binding(
                get: { showingHelp && horizontalSizeClass != .compact },
                set: { if !$0 { showingHelp = false } }
            )
        ) {
            helpContent
        }
    }

    private func kDisplay(for tokens: Int) -> String {
        let kValue = Double(tokens) / 1_000.0
        let isFractional = kValue.rounded(.down) != kValue
        let format = isFractional ? "%.2fk tokens" : "%.0fk tokens"
        return String(format: format, kValue)
    }
}
