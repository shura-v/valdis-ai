import SwiftUI

struct ChatConversationView: View {
    let messages: [MessageSnapshot]
    let assistantState: AssistantService.State
    let availableWidth: CGFloat
    let availableHeight: CGFloat
    let onRetry: (MessageSnapshot) -> Void
    let bottomId: UUID = UUID()

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading) {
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
                    Spacer()
                        .id(bottomId)
                }
                .padding(20)
                .onChange(of: assistantState) { old, new in
                    guard old != .idle, new == .idle else { return }
                    DispatchQueue.main.async {
                        withAnimation { proxy.scrollTo(bottomId, anchor: .bottom) }
                    }
                }
                .onChange(of: messages.count) { previousCount, newCount in
                    if newCount > previousCount, let last = messages.last {
                        withAnimation {
                            proxy.scrollTo(last.id, anchor: .top)
                        }
                    }
                }
            }
        }
    }
}
