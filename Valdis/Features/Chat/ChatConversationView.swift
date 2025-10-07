import SwiftUI

struct ChatConversationView: View {
    let messages: [ChatMessage]
    let assistantState: AssistantService.State
    let availableWidth: CGFloat

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    ForEach(messages) { message in
                        ChatMessageRowView(message: message, containerWidth: availableWidth)
                            .id(message.id)
                    }

                    ChatStatusLine(state: assistantState)

                    Spacer(minLength: 16)
                }
                .frame(maxHeight: .infinity)
                .padding(.top, 20)
                .padding(.horizontal, 20)
            }
            .onChange(of: messages) {
                scrollToBottom(proxy)
            }
            .onChange(of: assistantState) {
                scrollToBottom(proxy)
            }
            .onAppear {
                scrollToBottom(proxy, animated: false)
            }
        }
    }

    private func scrollToBottom(_ proxy: ScrollViewProxy, animated: Bool = true) {
        guard let lastUserMessage = messages.last(where: { $0.role == .user }) else { return }
        if animated {
            withAnimation(.easeInOut(duration: 0.2)) {
                proxy.scrollTo(lastUserMessage.id, anchor: .top)
            }
        } else {
            proxy.scrollTo(lastUserMessage.id, anchor: .top)
        }
    }
}
