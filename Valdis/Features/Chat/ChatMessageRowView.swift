import MarkdownUI
import SwiftUI

struct ChatMessageRowView: View {
    let message: MessageSnapshot
    let containerWidth: CGFloat

    var body: some View {
        switch message.role {
        case .assistant:
            switch message.state {
            case .cancelled:
                Text("Response was cancelled")
                    .font(.system(size: 15))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            case .streaming:
                VStack(alignment: .leading, spacing: 8) {
                    if message.text.isEmpty == false {
                        assistantMarkdown(message.text)
                    }

                    HStack(spacing: 8) {
                        ProgressView()
                            .progressViewStyle(.circular)
                            .controlSize(.small)

                        Text("Generating response…")
                            .font(.system(size: 15))
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
            case .error:
                HStack(spacing: 6) {
                    Image(systemName: "xmark.circle.fill")
                    Text(message.text.isEmpty ? "Assistant run failed" : message.text)
                }
                .foregroundStyle(.red)
                .font(.system(size: 15))
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
            default:
                assistantMarkdown(message.text)
            }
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

private extension ChatMessageRowView {
    @ViewBuilder
    func assistantMarkdown(_ text: String) -> some View {
        Markdown(text)
            .markdownTheme(.docC)
            .markdownTextStyle {
                FontSize(15)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
    }
}

