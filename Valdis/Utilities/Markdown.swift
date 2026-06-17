//
//  Markdown.swift
//  Valdis
//
//  Created by super on 04.01.2026.
//
import SwiftUI
import Textual

/// Convenience picker so you can switch rendering mode at call site.
struct MarkdownText: View {
    enum Kind {
        case inline
        case structured
    }

    let kind: Kind
    let markdown: String

    init(_ markdown: String, kind: Kind = .structured) {
        self.kind = kind
        self.markdown = markdown
    }

    var body: some View {
        Group {
            switch kind {
            case .inline:
                TextualInline(markdown: markdown)
            case .structured:
                TextualStructured(markdown: markdown)
            }
        }
        .textual.textSelection(.enabled)
    }
}

/// A tiny wrapper around Textual's `InlineText` (best for short, single-flow content).
private struct TextualInline: View {
    let markdown: String

    var body: some View {
        InlineText(markdown: markdown)
            .font(.system(size: AppFonts.conversation))
    }
}

/// A wrapper around Textual's `StructuredText` (best for full markdown documents: lists, headings, code blocks, etc.).
private struct TextualStructured: View {
    let markdown: String

    var body: some View {
        StructuredText(markdown: markdown)
            .font(.system(size: AppFonts.conversation))
            .textual.codeBlockStyle(ToolbarCodeBlockStyle())
            .textual.structuredTextStyle(.gitHub)
            .textual.textSelection(.enabled)
            .textual.overflowMode(.wrap)
    }
}

/// Code blocks in the built-in styles are scrollable regions (to support long lines).
/// In a chat `List`/`ScrollView`, that tends to steal the wheel/trackpad scroll.
/// This style renders code blocks as a regular (non-scrollable) block so the parent keeps scrolling.
private struct ToolbarCodeBlockStyle: StructuredText.CodeBlockStyle {
    private let showsCopyButton = false

    @Environment(\.colorScheme) private var colorScheme

    func makeBody(configuration: Configuration) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text(languageName(for: configuration.languageHint))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                Spacer(minLength: 8)

                if showsCopyButton {
                    CopyToClipboardButton(
                        help: "Copy code",
                        buttonStyle: .borderless
                    ) {
                        configuration.codeBlock.copyToPasteboard()
                    }
                }
            }
            .padding(.leading, 14)
            .padding(.trailing, 8)
            .padding(.vertical, 6)
            .background(toolbarBackground)

            configuration.label
                .font(.system(size: AppFonts.code).monospaced())
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 16)
                .padding(.horizontal, 16)
                .background(codeBackground)
                // Disable the inner scrollable region so it doesn't steal wheel/trackpad scrolling
                // from the surrounding chat `List`/`ScrollView`.
                .scrollDisabled(true)
        }
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .textual.blockSpacing(.fontScaled(top: 1.0, bottom: 1.0))
    }

    private var codeBackground: Color {
        colorScheme == .light
            ? Color.black.opacity(0.05)
            : Color.white.opacity(0.05)
    }

    private var toolbarBackground: Color {
        colorScheme == .light
            ? Color.black.opacity(0.08)
            : Color.white.opacity(0.08)
    }

    private func languageName(for languageHint: String?) -> String {
        guard let languageHint, !languageHint.isEmpty else {
            return "Plain text"
        }
        return languageHint
    }
}
