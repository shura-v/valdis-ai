//
//  PortraitOnly.swift
//  Valdis
//
//  Created by Alexander Vlasov on 20. 8. 2025..
//

import SwiftUI

/// Renders children everywhere **except** on iPhone in landscape.
/// - iPhone landscape (verticalSizeClass == .compact) → hides content
/// - iPhone portrait / iPad / macOS → shows content
struct PortraitOnly<Content: View>: View {
    private let content: () -> Content

    init(@ViewBuilder content: @escaping () -> Content) {
        self.content = content
    }

    var body: some View {
        #if os(macOS)
            content()
        #else
            _PortraitOnlyiOS(content: content)
        #endif
    }
}

private struct _PortraitOnlyiOS<Content: View>: View {
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    let content: () -> Content

    var body: some View {
        Group {
            if isAllowedToRender {
                content()
            } else {
                // Hidden in iPhone landscape; keep layout minimal
                EmptyView()
            }
        }
    }

    private var isAllowedToRender: Bool {
        // Only restrict on iPhone in landscape. On iPad vertical size class is usually .regular.
        #if os(iOS)
            return UIDevice.current.userInterfaceIdiom != .phone
        #else
            // When verticalSizeClass is .compact → typically iPhone landscape
            return verticalSizeClass != .compact
        #endif
    }
}
