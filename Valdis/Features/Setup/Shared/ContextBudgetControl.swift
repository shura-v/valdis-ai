//
//  ContextBudgetControl.swift
//  Valdis
//
//  Created by OpenAI Assistant on 2026-01-07.
//

import SwiftUI

struct ContextBudgetControl: View {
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
            Text("Limits how much chat history is included with each request.")
            Text("More memory can improve continuity, but may be slower or cost more.")
        }
        .frame(maxWidth: 280)
        .padding(16)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                HStack(spacing: 6) {
                    Text("Conversation memory")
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

                Text("\(value / 1024)k tokens")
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
}
