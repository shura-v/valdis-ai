import SwiftUI

struct ChatConversationView: View {
    let messages: [MessageSnapshot]
    let assistantState: AssistantService.State
    let availableWidth: CGFloat
    let availableHeight: CGFloat
    let onRetry: (MessageSnapshot) -> Void
    let bottomId: UUID = UUID()
    
    @State private var hasInitiallyScrolled = false
    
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
                        ForEach(Array(messages.enumerated()), id: \.element.id) { index, message in
                            let isLastMessage = message.id == messages.last?.id
                            let isLastAssistantMessage = isLastMessage && message.role == .assistant
                            let minHeight = isLastAssistantMessage ? max(0, availableHeight - 100) : 0
                            
                            ChatMessageRowView(
                                message: message,
                                containerWidth: availableWidth,
                                onRetry: { onRetry(message) }
                            )
                            .frame(minHeight: message.role == .assistant ? minHeight : 0)
                            .id(message.id)
                        }
                    }
                    .id(bottomId)
                }
                .padding(.trailing, 12)
                .padding(.leading, 24)
                .background(.clear)
                .onChange(of: messages.count) { previousCount, newCount in
                    if newCount > previousCount, let lastMessage = messages.last {
                        withAnimation(.easeOut(duration: 0.3)) {
                            proxy.scrollTo(lastMessage.id, anchor: .bottom)
                        }
                    }
                }
                .onAppear {
                    Task {
                        proxy.scrollTo(bottomId, anchor: .bottom)
                    }
                }
            }
        }
    }
}
