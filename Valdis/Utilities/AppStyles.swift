//
//  AppStyles.swift
//  Valdis
//
//  Created by super on 12.10.2025.
//
import SwiftUI

extension Color {
    static func monochrome(_ x: CGFloat) -> Color {
        .init(red: x / 255, green: x / 255, blue: x / 255)
    }
}

extension View {
    func appConversationPaddingHorizontal() -> some View {
        self.padding(.horizontal, 24)
    }
}

// MARK: - Metrics (namespaced)
enum AppSpacing {
    static let conversationHorizontal: CGFloat = 24

    static let composerContainerHorizontal: CGFloat = 8
    #if os(iOS)
        static let composerContainerBottom: CGFloat = 0
    #else
        static let composerContainerBottom: CGFloat = 8
    #endif
}

enum AppStyles {
    static let mainContainerMaxWidth: CGFloat = 960
}

// MARK: - Fonts (namespaced)
enum AppFonts {
#if os(iOS)
    static let conversation = 18.0
#else
    static let conversation = 16.0
#endif
#if os(iOS)
    static let code = 16.0
#else
    static let code = 15.0
#endif
}

// MARK: - View helpers
extension View {
    /// App-wide background that respects system background color.
    @ViewBuilder
    func appBackground() -> some View {
        Backdrop {
            self.modifier(AutoAppBackground())
        }
    }

    /// Applies app-specific padding based on platform.
    @ViewBuilder
    func appComposerContainerPadding() -> some View {
        #if os(iOS)
            self.padding(.horizontal, AppSpacing.composerContainerHorizontal)
        #else
            self.padding(.horizontal, AppSpacing.composerContainerHorizontal)
                .padding(.bottom, AppSpacing.composerContainerBottom)
        #endif
    }

    @ViewBuilder
    func appComposerPadding() -> some View {
        self
            #if os(iOS)
                .padding(.top, 4)
                .padding(.trailing, 4)
                .padding(.bottom, 8)
                .padding(.leading, 8)
            #else
                .padding(10)
                .padding(.top, 4)
            #endif
    }
}

private struct AutoAppBackground: ViewModifier {
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        content
            .background(.background)
    }

    private var gradient: [Color] {
        scheme == .dark
            ? [Color.monochrome(32), Color.monochrome(22)] : [Color.monochrome(255), Color.monochrome(235)]
    }
}
