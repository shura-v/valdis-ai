import SwiftUI
import MarkdownUI

struct ChatMessageRowView: View {
    let message: ChatMessage
    let containerWidth: CGFloat

    var body: some View {
        switch message.role {
        case .assistant:
            Markdown(message.text)
                .markdownTheme(.gitHub)
                .frame(maxWidth: .infinity, alignment: .leading)
        case .user:
            HStack(alignment: .top, spacing: 12) {
                Spacer(minLength: 0)

                Markdown(message.text)
                    .markdownTheme(.gitHub)
                    .padding(.vertical, 10)
                    .padding(.horizontal, 14)
                    .background(ChatUserBubbleBackground())
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .frame(maxWidth: containerWidth * 0.66, alignment: .leading)
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }
}
