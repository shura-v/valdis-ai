import SwiftUI

struct ChatConversationView: View {
    let messages: [ChatMessage]
    let assistantState: AssistantService.State
    let availableWidth: CGFloat
    let availableHeight: CGFloat
    let spacerId = UUID()

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    ForEach(messages) { message in
                        ChatMessageRowView(message: message, containerWidth: availableWidth)
                            .id(message.id)
                    }

                    ChatStatusLine(state: assistantState)
                        .frame(
                            minHeight: assistantState == .speaking ? availableHeight * 0.4 : nil,
                            alignment: .top
                        )

                    Spacer(minLength: 16)
                        .id(spacerId)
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
        if animated {
            withAnimation(.easeInOut(duration: 0.2)) {
                proxy.scrollTo(spacerId, anchor: .bottom)
            }
        } else {
            proxy.scrollTo(spacerId, anchor: .bottom)
        }
    }
}
