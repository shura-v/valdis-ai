//
//  Markdown.swift
//  Valdis
//
//  Created by super on 04.01.2026.
//
import SwiftUI
import MarkdownUI
import Textual

/// Convenience picker so you can switch rendering mode at call site.
struct MarkdownText: View {
    enum Kind {
        case inline
        case structured
        case legacy
    }

    let kind: Kind
    let markdown: String

    init(_ markdown: String, kind: Kind = .legacy) {
        self.kind = kind
        self.markdown = markdown
    }

    var body: some View {
        switch kind {
        case .inline:
            TextualInline(markdown: markdown)
        case .structured:
            TextualStructured(markdown: markdown)
        case .legacy:
            LegacyMarkdownUI(markdown: markdown)
        }
    }
}

private struct LegacyMarkdownUI: View {
    @Environment(\.colorScheme) private var colorScheme

    let markdown: String
    
    private let codeFont =
        Font
        .system(size: AppFonts.code)
        .monospaced()

    var body: some View {
        Markdown(markdown)
            .markdownTextStyle { FontSize(AppFonts.conversation) }
            .markdownBlockStyle(\.codeBlock) { (configuration: CodeBlockConfiguration) in
                VStack(alignment: .leading, spacing: 0) {
                    HStack {
                        if let language = configuration.language, !language.isEmpty {
                            Text(language)
                                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }

                        Spacer()

                        CopyToClipboardButton(
                            text: configuration.content,
                            help: "Copy code",
                            buttonStyle: .plain
                        )
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .padding(.leading, 16)
                    .padding(.trailing, 16)
                    .background(
                        colorScheme == .light
                            ? Color.black.opacity(0.06)
                            : Color.black.opacity(0.12)
                    )

                    Text(configuration.content)
                        .font(codeFont)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                        .padding(.vertical, 12)
                        .padding(.horizontal, 16)
                }
                .background(
                    colorScheme == .light
                        ? Color.black.opacity(0.05)
                        : Color.white.opacity(0.05)
                )
                .clipShape(.rect(cornerRadius: 16))
                .padding(.top, 12)
            }
            .markdownTheme(.docC)
            .textSelection(.enabled)
    }
}

/// A tiny wrapper around Textual's `InlineText` (best for short, single-flow content).
private struct TextualInline: View {
    let markdown: String

    var body: some View {
        InlineText(markdown: markdown)
            .font(.system(size: AppFonts.conversation))
            .textual.textSelection(.enabled)
    }
}

/// A wrapper around Textual's `StructuredText` (best for full markdown documents: lists, headings, code blocks, etc.).
private struct TextualStructured: View {
    let markdown: String

    var body: some View {
        StructuredText(markdown: markdown)
            .font(.system(size: AppFonts.conversation))
            .textual.structuredTextStyle(.gitHub)
            .textual.codeBlockStyle(NonScrollableCodeBlockStyle())
            .textual.textSelection(.enabled)
            .textual.overflowMode(.wrap)
            .textual.codeBlockStyle(.gitHub)
    }
}

/// Code blocks in the built-in styles are scrollable regions (to support long lines).
/// In a chat `List`/`ScrollView`, that tends to steal the wheel/trackpad scroll.
/// This style renders code blocks as a regular (non-scrollable) block so the parent keeps scrolling.
private struct NonScrollableCodeBlockStyle: StructuredText.CodeBlockStyle {
    @Environment(\.colorScheme) private var colorScheme

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: AppFonts.code).monospaced())
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 12)
            .padding(.horizontal, 16)
            .background(
                colorScheme == .light
                    ? Color.black.opacity(0.05)
                    : Color.white.opacity(0.05)
            )
            // Disable the inner scrollable region so it doesn't steal wheel/trackpad scrolling
            // from the surrounding chat `List`/`ScrollView`.
            .scrollDisabled(true)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .textual.blockSpacing(.fontScaled(top: 1.0, bottom: 1.0))
    }
}

