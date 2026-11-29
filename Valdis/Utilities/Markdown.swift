//
//  Markdown.swift
//  Valdis
//
//  Created by super on 04.01.2026.
//
import MarkdownView
import SwiftUI

#if canImport(AppKit)
    import AppKit
#elseif canImport(UIKit)
    import UIKit
#endif

/// Wrapper around `Lakr233/MarkdownView` configured with Valdis typography.
struct MarkdownText: View {
    let markdown: String
    let isStreaming: Bool?
    let hugsContentWidth: Bool

    init(
        _ markdown: String,
        isStreaming: Bool? = nil,
        hugsContentWidth: Bool = false
    ) {
        self.markdown = markdown
        self.isStreaming = isStreaming
        self.hugsContentWidth = hugsContentWidth
    }

    var body: some View {
        if hugsContentWidth {
            HuggingMarkdownViewRepresentable(markdown: markdown, theme: Self.theme)
        } else {
            let view = MarkdownView(markdown, theme: Self.theme)
            if let isStreaming {
                view.streaming(isStreaming)
            } else {
                view
            }
        }
    }

    @MainActor
    private static let theme: MarkdownTheme = {
        var theme = MarkdownTheme.default
        theme.align(to: AppFonts.conversation)
        theme.fonts.code = .monospacedSystemFont(ofSize: AppFonts.code, weight: .regular)
        return theme
    }()
}

@MainActor
private final class HuggingMarkdownCoordinator {
    var lastMarkdown: String?
    var lastTheme: MarkdownTheme?
    var lastProposedWidth: CGFloat = 0

    func update(_ view: MarkdownTextView, markdown: String, theme: MarkdownTheme) {
        guard lastMarkdown != markdown || lastTheme != theme else { return }
        lastMarkdown = markdown
        lastTheme = theme
        let content = MarkdownContent(markdown: markdown, theme: theme)
        view.setContentImmediately(content, theme: theme)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, for view: MarkdownTextView) -> CGSize? {
        if proposal.width == 0 {
            return .zero
        }
        let maxWidth: CGFloat
        if let proposed = proposal.width, proposed.isFinite, proposed > 0 {
            maxWidth = proposed
            lastProposedWidth = proposed
        } else if lastProposedWidth > 0 {
            maxWidth = lastProposedWidth
        } else if view.bounds.width > 0 {
            maxWidth = view.bounds.width
        } else {
            return nil
        }
        let measured = view.boundingSize(for: maxWidth)
        return CGSize(
            width: min(ceil(measured.width), maxWidth),
            height: ceil(measured.height)
        )
    }
}

#if canImport(AppKit)
    private struct HuggingMarkdownViewRepresentable: NSViewRepresentable {
        let markdown: String
        let theme: MarkdownTheme

        func makeNSView(context: Context) -> MarkdownTextView {
            let view = MarkdownTextView()
            context.coordinator.update(view, markdown: markdown, theme: theme)
            return view
        }

        func updateNSView(_ nsView: MarkdownTextView, context: Context) {
            context.coordinator.update(nsView, markdown: markdown, theme: theme)
        }

        func sizeThatFits(
            _ proposal: ProposedViewSize,
            nsView: MarkdownTextView,
            context: Context
        ) -> CGSize? {
            context.coordinator.sizeThatFits(proposal, for: nsView)
        }

        func makeCoordinator() -> HuggingMarkdownCoordinator {
            HuggingMarkdownCoordinator()
        }
    }
#elseif canImport(UIKit)
    private struct HuggingMarkdownViewRepresentable: UIViewRepresentable {
        let markdown: String
        let theme: MarkdownTheme

        func makeUIView(context: Context) -> MarkdownTextView {
            let view = MarkdownTextView()
            context.coordinator.update(view, markdown: markdown, theme: theme)
            return view
        }

        func updateUIView(_ uiView: MarkdownTextView, context: Context) {
            context.coordinator.update(uiView, markdown: markdown, theme: theme)
        }

        func sizeThatFits(
            _ proposal: ProposedViewSize,
            uiView: MarkdownTextView,
            context: Context
        ) -> CGSize? {
            context.coordinator.sizeThatFits(proposal, for: uiView)
        }

        func makeCoordinator() -> HuggingMarkdownCoordinator {
            HuggingMarkdownCoordinator()
        }
    }
#endif
