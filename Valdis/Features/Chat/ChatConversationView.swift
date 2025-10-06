import SwiftUI

struct ChatConversationView: View {
    let messages: [ChatMessage]
    let assistantState: AssistantService.State
    let status: ChatStatusDescriptor?
    let availableWidth: CGFloat

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(messages) { message in
                        ChatMessageRowView(message: message, containerWidth: availableWidth)
                            .id(message.id)
                    }

                    if let status {
                        ChatStatusLine(descriptor: status)
                            .padding(.top, 8)
                    }
                }
                .padding(.vertical, 20)
                .padding(.horizontal, 20)
            }
            .background(ChatBackgroundStyle())
            .onChange(of: messages) { _ in
                scrollToBottom(proxy)
            }
            .onChange(of: assistantState) { _ in
                scrollToBottom(proxy)
            }
            .onAppear {
                scrollToBottom(proxy, animated: false)
            }
        }
    }

    private func scrollToBottom(_ proxy: ScrollViewProxy, animated: Bool = true) {
        guard let lastID = messages.last?.id else { return }
        if animated {
            withAnimation(.easeInOut(duration: 0.2)) {
                proxy.scrollTo(lastID, anchor: .bottom)
            }
        } else {
            proxy.scrollTo(lastID, anchor: .bottom)
        }
    }
}
