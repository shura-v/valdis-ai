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

struct HelpButton<Content: View>: View {
    var accessibilityLabel: String = "Help"
    var sheetHeight: CGFloat = 180
    @ViewBuilder var content: () -> Content

    @State private var isShowing = false
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    var body: some View {
        Button {
            isShowing.toggle()
        } label: {
            helpIcon
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityLabel)
        .sheet(
            isPresented: Binding(
                get: { isShowing && horizontalSizeClass == .compact },
                set: { if !$0 { isShowing = false } }
            )
        ) {
            helpContainer
                .presentationDetents([.height(sheetHeight)])
                .presentationDragIndicator(.visible)
        }
        .popover(
            isPresented: Binding(
                get: { isShowing && horizontalSizeClass != .compact },
                set: { if !$0 { isShowing = false } }
            )
        ) {
            helpContainer
        }
    }

    @ViewBuilder
    private var helpIcon: some View {
        Image(systemName: "questionmark.circle.fill")
            .foregroundStyle(.secondary)
    }

    private var helpContainer: some View {
        VStack(alignment: .leading, spacing: 12) {
            content()
        }
        .multilineTextAlignment(.leading)
        .fixedSize(horizontal: false, vertical: true)
        #if os(macOS)
            .frame(width: 280, alignment: .leading)
        #endif
        .padding(16)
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

    @ViewBuilder
    func appGlassEffect(_ style: AppGlassStyle = .regular) -> some View {
        if #available(iOS 26, macOS 26, *) {
            self.glassEffect(style.glassStyle)
        } else {
            self.background(.regularMaterial)
        }
    }

    @ViewBuilder
    func appGlassEffect(_ style: AppGlassStyle = .regular, in shape: some Shape) -> some View {
        if #available(iOS 26, macOS 26, *) {
            self.glassEffect(style.glassStyle, in: shape)
        } else {
            self.background(.regularMaterial, in: shape)
        }
    }
}

enum AppGlassStyle {
    case regular

    @available(iOS 26, macOS 26, *)
    var glassStyle: Glass {
        switch self {
        case .regular:
            return .regular
        }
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
