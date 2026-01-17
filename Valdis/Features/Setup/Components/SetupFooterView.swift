//
//  SetupFooterView.swift
//  Valdis
//
//  Created by Alexander Vlasov on 14. 8. 2025..
//

import SwiftUI

enum SetupFooterStyle {
    #if os(macOS)
        static let height: Double = 132
    #else
        static let height: Double = 160
    #endif
}

/// A full-width, padded footer card for setup steps.
/// Use inside a Form/ScrollView; it will expand to the container width with nice insets.
struct SetupFooterView<Content: View>: View {
    let content: () -> Content
    @Environment(\.setupDisplayContext) private var displayContext
    #if os(iOS)
        @State private var keyboardVisible = false
    #endif

    init(@ViewBuilder content: @escaping () -> Content) {
        self.content = content
    }

    var body: some View {
        Group {
            #if os(iOS)
                if keyboardVisible {
                    EmptyView()
                } else {
                    footerContent
                }
            #else
                footerContent
            #endif
        }
        #if os(iOS)
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
                keyboardVisible = true
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
                keyboardVisible = false
            }
        #endif
    }

    private var footerContent: some View {
        Group {
            Divider()
            main
        }
    }

    var main: some View {
        VStack(alignment: .center, spacing: 0) {
            content()
                #if os(iOS)
                    .padding(.horizontal, 60)
                #else
                    .padding(.horizontal, 80)
                #endif
                    .frame(maxWidth: 600, alignment: .center)
        }
        .frame(maxWidth: .infinity, alignment: .center)
        .frame(height: SetupFooterStyle.height)
        .background(.ultraThinMaterial)
        .ignoresSafeArea(edges: .bottom)
        #if os(iOS)
            .hideKeyboardOnTap()
        #endif
    }
}

#if os(iOS)
/// A lightweight footer container for use inside Form section footers.
struct SetupFormFooterView<Content: View>: View {
    let content: () -> Content

    init(@ViewBuilder content: @escaping () -> Content) {
        self.content = content
    }

    var body: some View {
        VStack(alignment: .center, spacing: 8) {
            content()
        }
        .frame(maxWidth: .infinity, alignment: .center)
        .padding(.horizontal, 32)
        .padding(.bottom, 32)
    }
}
#endif
