import MarkdownUI
import SwiftUI

struct ChatMessageRowView: View {
    let message: MessageSnapshot
    let containerWidth: CGFloat

    var body: some View {
        switch message.role {
        case .assistant, .system:
            Markdown(message.text)
                .markdownTheme(.docC)
                .markdownTextStyle {
                    FontSize(15)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        case .user:
            HStack {
                Spacer()

                Markdown(message.text)
                    .markdownTheme(.docC)
                    .markdownTextStyle { FontSize(15) }
                    .padding(.vertical, 10)
                    .padding(.horizontal, 14)
                    .background(.gray.opacity(0.2))
                    .cornerRadius(16)
                    .frame(maxWidth: containerWidth * 2 / 3, alignment: .trailing)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

