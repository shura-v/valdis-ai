//
//  Markdown.swift
//  Valdis
//
//  Created by super on 04.01.2026.
//
import SwiftUI
import SwiftStreamingMarkdown

struct MarkdownText: View {
    let markdown: String

    init(_ markdown: String) {
        self.markdown = markdown
    }

    var body: some View {
        MarkdownView(text: markdown)
            .textSelection(.enabled)
    }
}
