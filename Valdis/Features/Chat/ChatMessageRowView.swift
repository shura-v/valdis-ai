import MarkdownUI
import SwiftUI

struct ChatMessageRowView: View {
    let message: ChatMessage
    let containerWidth: CGFloat

    var body: some View {
        switch message.role {
        case .assistant:
            Markdown(message.text)
                .markdownTheme(.docC)
                .markdownTextStyle {
                    FontSize(15)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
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
            }
        }
    }
}

#Preview {
    VStack(spacing: 20) {
        ChatMessageRowView(
            message: ChatMessage(role: .assistant, text: "This is a sample assistant message."),
            containerWidth: 800
        )
        ChatMessageRowView(
            message: ChatMessage(
                role: .user,
                text: "And this is a user message that you can use to test different materials or background styles."
            ),
            containerWidth: 800
        )
    }
    .padding()
    .background(Color.gray.opacity(0.1))
}
