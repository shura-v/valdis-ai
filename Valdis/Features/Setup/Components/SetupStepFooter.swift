//
//  StepFooter.swift
//  Valdis
//
//  Created by Alexander Vlasov on 14. 8. 2025..
//

import SwiftUI

/// A full-width, padded footer card for setup steps.
/// Use inside a Form/ScrollView; it will expand to the container width with nice insets.
struct SetupStepFooter<Content: View>: View {
    let content: () -> Content

    init(@ViewBuilder content: @escaping () -> Content) {
        self.content = content
    }

    var body: some View {
        ZStack {
            VStack(alignment: .leading, spacing: 0) {
                content()
                    .padding(.horizontal, 80)
                    .frame(maxWidth: .infinity, alignment: .leading)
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
            SetupStepFooter {
                VStack(alignment: .leading, spacing: 6) {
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
