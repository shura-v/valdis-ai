//
//  SetupFooterView.swift
//  Valdis
//
//  Created by Alexander Vlasov on 14. 8. 2025..
//

import SwiftUI

/// A full-width, padded footer card for setup steps.
/// Use inside a Form/ScrollView; it will expand to the container width with nice insets.
struct SetupFooterView<Content: View>: View {
    let content: () -> Content
    let alignment: HorizontalAlignment

    init(@ViewBuilder content: @escaping () -> Content) {
        self.content = content
        #if os(iOS)
        self.alignment = .leading
        #else
        self.alignment = .center
        #endif
    }

    var body: some View {
        ZStack {
            VStack(alignment: self.alignment, spacing: 0) {
                content()
                    .padding(.horizontal, 80)
                    .frame(maxWidth: .infinity)
            }
            .frame(height: SetupStepFooterHeight)
            .background(.ultraThinMaterial)
            .ignoresSafeArea(edges: .bottom)
        }
    }
}

#Preview {
    ScrollView {
        VStack(spacing: 20) {
            SetupFooterView {
                VStack(alignment: .center, spacing: 6) {
                    Text("Multiple lines with a link:")
                        .font(.headline)
                    Text("Line 1: Some informative text.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Text("Line 2: Additional details here.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Link(
                        "Visit Apple",
                        destination: URL(string: "https://apple.com")!
                    )
                    .padding(.top, 4)
                }
            }
        }
        .padding(.vertical, 24)
    }
}
