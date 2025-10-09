import SwiftUI

struct ChatConversationView: View {
    let messages: [MessageSnapshot]
    let assistantState: AssistantService.State
    let availableWidth: CGFloat
    let availableHeight: CGFloat
    let onRetry: (MessageSnapshot) -> Void

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if messages.isEmpty {
                        ChatStatusLine(state: assistantState)
                    }
                    ForEach(messages) { message in
                        let isLast = message == messages.last

                        ChatMessageRowView(message: message, containerWidth: availableWidth, onRetry: { onRetry(message) })
                            .id(message.id)

                        if isLast {
                            ChatStatusLine(state: assistantState)
                        }
                    }
                }
                .padding(20)
            }
        }
    }
}
