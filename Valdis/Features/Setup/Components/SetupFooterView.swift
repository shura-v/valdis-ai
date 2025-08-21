//
//  SetupFooterView.swift
//  Valdis
//
//  Created by Alexander Vlasov on 14. 8. 2025..
//

import SwiftUI

enum SetupFooterStyle {
    #if os(macOS)
        static let boxAlignment: HorizontalAlignment = .center
        static let textAlignment: TextAlignment = .center
        static let frameAlignment: Alignment = .center
        static let height: Double = 132
    #else
        static let boxAlignment: HorizontalAlignment = .center
        static let textAlignment: TextAlignment = .center
        static let frameAlignment: Alignment = .center
        static let height: Double = 160
    #endif
}

/// A full-width, padded footer card for setup steps.
/// Use inside a Form/ScrollView; it will expand to the container width with nice insets.
struct SetupFooterView<Content: View>: View {
    let content: () -> Content

    init(@ViewBuilder content: @escaping () -> Content) {
        self.content = content
    }

    var body: some View {
        PortraitOnly {
            ZStack {
                VStack(alignment: SetupFooterStyle.boxAlignment) {
                    content().frame(maxWidth: 600)
                }
                .padding(.horizontal, 60)
                .frame(maxWidth: .infinity)
                .frame(height: SetupFooterStyle.height)
                .background(.ultraThinMaterial)
                .ignoresSafeArea(edges: .bottom)
            }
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
