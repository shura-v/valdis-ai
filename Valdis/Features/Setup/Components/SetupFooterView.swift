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
    @Environment(\.verticalSizeClass) var verticalSizeClass
    @Environment(\.setupDisplayContext) private var displayContext

    init(@ViewBuilder content: @escaping () -> Content) {
        self.content = content
    }

    var body: some View {
        if verticalSizeClass == .compact {
            Color.clear
        } else {
            Group {
                Divider()
                main
            }
        }
    }

    var main: some View {
        VStack(alignment: SetupFooterStyle.boxAlignment, spacing: 0) {
            content()
                #if os(iOS)
                    .padding(.horizontal, 60)
                #else
                    .padding(.horizontal, 80)
                #endif
                .frame(maxWidth: 600, alignment: SetupFooterStyle.frameAlignment)
        }
        .frame(maxWidth: .infinity, alignment: SetupFooterStyle.frameAlignment)
        .frame(height: SetupFooterStyle.height)
        .background(.ultraThinMaterial)
        .ignoresSafeArea(edges: .bottom)
        #if os(iOS)
            .hideKeyboardOnTap()
        #endif
    }
}
