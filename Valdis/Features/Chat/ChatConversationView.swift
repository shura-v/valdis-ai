import SwiftUI

struct ChatConversationView: View {
    let messages: [MessageSnapshot]
    let assistantState: AssistantService.State
    let availableWidth: CGFloat
    let availableHeight: CGFloat
    let onRetry: (MessageSnapshot) -> Void
    private static let bottomAnchor = "chat-conversation-bottom-anchor"
    @State private var streamingAssistantMessageId: MessageSnapshot.ID?

    var body: some View {
        Group {
            switch assistantState {
            case .idle:
                conversations
            case .loading:
                HStack(spacing: 8) {
                    ProgressView()
                        .progressViewStyle(.circular)
                        .controlSize(.small)

                    Text("Loading conversation…")
                        .font(.system(size: 15))
                        .foregroundStyle(.secondary)
                }
            case .error(let message):
                HStack(spacing: 4) {
                    Image(systemName: "xmark.octagon.fill")
                    Text(message)
                }
                .foregroundStyle(.red)
                .font(.system(size: 15))
            }
        }
    }

    var conversations: some View {
        // Основной контент чата
        ScrollViewReader { proxy in
            ScrollView {
                VStack {
                    Spacer(minLength: 20)
                    VStack(spacing: 0) {
                        ForEach(messages, id: \.id) { message in
                            ChatMessageRowView(
                                message: message,
                                containerWidth: availableWidth,
                                onRetry: { onRetry(message) }
                            )
                            .frame(minHeight: streamingMinHeight(for: message))
                            .id(message.id)
                            .frame(maxWidth: 960)
                            .padding(.horizontal, 24)
                        }
                        Color.clear
                            .frame(height: 1)
                            .id(Self.bottomAnchor)
                    }
                }
                .background(.clear)
                .onChange(of: messages.last?.id) { previousId, newId in
                    guard let newId, newId != previousId else { return }
                    proxy.scrollTo(newId, anchor: .bottom)
                }
                .onChange(of: messages.last?.state) { previousState, newState in
                    guard let lastMessage = messages.last,
                        lastMessage.role == .assistant
                    else {
                        streamingAssistantMessageId = nil
                        return
                    }

                    if newState == .streaming, previousState != .streaming {
                        streamingAssistantMessageId = lastMessage.id
                        proxy.scrollTo(lastMessage.id, anchor: .bottom)
                    } else if newState != .streaming {
                        streamingAssistantMessageId = nil
                    }
                }
                .onAppear {
                    Task {
                        proxy.scrollTo(Self.bottomAnchor, anchor: .bottom)
                    }
                }
            }
        }
    }
}

private extension ChatConversationView {
    func streamingMinHeight(for message: MessageSnapshot) -> CGFloat? {
        guard streamingAssistantMessageId == message.id else { return nil }
        return max(availableHeight - 100, 0)
    }
}
