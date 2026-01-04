//
//  Markdown.swift
//  Valdis
//
//  Created by super on 04.01.2026.
//
import SwiftUI
import MarkdownUI

struct StructuredMarkdown: View {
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
