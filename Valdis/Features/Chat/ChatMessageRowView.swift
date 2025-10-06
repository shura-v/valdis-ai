import SwiftUI

struct ChatMessageRowView: View {
    let message: ChatMessage
    let containerWidth: CGFloat

    var body: some View {
        switch message.role {
        case .assistant:
            Text(attributedText)
                .font(.body)
                .frame(maxWidth: .infinity, alignment: .leading)
        case .user:
            HStack(alignment: .top, spacing: 12) {
                Spacer(minLength: 0)

                Text(attributedText)
                    .font(.body)
                    .padding(.vertical, 10)
                    .padding(.horizontal, 14)
                    .background(ChatUserBubbleBackground())
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .frame(maxWidth: containerWidth * 0.66, alignment: .leading)
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }

    private var attributedText: AttributedString {
        if let attributed = try? AttributedString(markdown: message.text) {
            return attributed
        }
        return AttributedString(message.text)
    }
}
