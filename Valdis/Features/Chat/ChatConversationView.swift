import SwiftUI

struct ChatConversationView: View {
    let messages: [MessageSnapshot]
    let assistantState: AssistantService.State
    let availableWidth: CGFloat
    let availableHeight: CGFloat
    let onRetry: (MessageSnapshot) -> Void
    let bottomId: UUID = UUID()
    
    @State private var hasInitiallyScrolled = false
    @State private var previousMessageCount = 0
    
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
                    VStack {
                        let lastMessage = messages.last
                        let precedingMessages = lastMessage.map { Array(messages.dropLast()) } ?? []

                        ForEach(precedingMessages, id: \.id) { message in
                            ChatMessageRowView(
                                message: message,
                                containerWidth: availableWidth,
                                onRetry: { onRetry(message) }
                            )
                            .id(message.id)
                        }

                        if let lastMessage {
                            ChatMessageRowView(
                                message: lastMessage,
                                containerWidth: availableWidth,
                                onRetry: { onRetry(lastMessage) }
                            )
                            .frame(minHeight: lastMessage.role == .assistant ? max(0, availableHeight - 100) : 0)
                            .id(lastMessage.id)
                        }
                    }
                    .id(bottomId)
                }
                .padding(.trailing, 12)
                .padding(.leading, 24)
                .background(.clear)
                .onChange(of: messages.count) { newCount in
                    if newCount > previousMessageCount, let lastMessage = messages.last {
                        withAnimation(.easeOut(duration: 0.3)) {
                            proxy.scrollTo(lastMessage.id, anchor: .bottom)
                        }
                    }

                    previousMessageCount = newCount
                }
                .onAppear {
                    Task {
                        proxy.scrollTo(bottomId, anchor: .bottom)
                    }

                    previousMessageCount = messages.count
                }
            }
        }
    }
}
