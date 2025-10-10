import SwiftUI

struct ChatConversationView: View {
    let messages: [MessageSnapshot]
    let assistantState: AssistantService.State
    let availableWidth: CGFloat
    let onRetry: (MessageSnapshot) -> Void
    private static let bottomAnchor = "chat-conversation-bottom-anchor"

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
                            .id(message.id)
                        }
                        Color.clear
                            .frame(height: 1)
                            .id(Self.bottomAnchor)
                    }
                }
                .padding(.trailing, 12)
                .padding(.leading, 24)
                .background(.clear)
                .onChange(of: messages.last?.id) { previousId, newId in
                    guard let newId, newId != previousId else { return }
                    proxy.scrollTo(newId, anchor: .bottom)
                }
                .onChange(of: messages.last?.state) { previousState, newState in
                    guard let lastMessage = messages.last,
                        lastMessage.role == .assistant,
                        lastMessage.state == .streaming
                    else { return }

                    print(lastMessage.text)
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
