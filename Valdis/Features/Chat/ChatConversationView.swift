import SwiftUI

private struct OuterWidthKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

private struct InnerWidthKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

struct ChatConversationView: View {
    let messages: [MessageSnapshot]
    let assistantState: AssistantService.State
    let conversationState: ConversationState
    let streamingMessageId: UUID?
    let availableWidth: CGFloat
    let availableHeight: CGFloat
    let onRetry: (MessageSnapshot) -> Void
    private static let bottomAnchor = "chat-conversation-bottom-anchor"
    @State private var outerWidth: CGFloat = 0
    @State private var innerWidth: CGFloat = 0

    private var padLeft: CGFloat {
        outerWidth > 0 && innerWidth > 0
            ? max(0, outerWidth - innerWidth)
            : 0
    }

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
        ScrollViewReader { proxy in
            ScrollView {
                VStack {
                    Spacer(minLength: 20)

                    messagesColumn
                        .frame(maxWidth: 960)
                        .padding(.horizontal, 16)
                        .padding(.leading, padLeft)

                    Color.clear
                        .frame(height: 1)
                        .id(Self.bottomAnchor)
                }
                .frame(maxWidth: .infinity)
                .overlay(
                    GeometryReader { g in
                        Color.clear.preference(key: InnerWidthKey.self, value: g.size.width)
                    }
                )
                .onChange(of: conversationState) { previousState, newState in
                    handleStreamingStateChange(previousState: previousState, newState: newState, proxy: proxy)
                }
                .onChange(of: streamingMessageId) { _, newStreamingId in
                    guard let newStreamingId, conversationState == .streaming else { return }
                    proxy.scrollTo(newStreamingId, anchor: .bottom)
                }
                .onAppear {
                    Task {
                        proxy.scrollTo(Self.bottomAnchor, anchor: .bottom)
                    }
                }
            }
            .overlay(
                GeometryReader { g in
                    Color.clear.preference(key: OuterWidthKey.self, value: g.size.width)
                }
            )
        }
        .onPreferenceChange(OuterWidthKey.self) { outerWidth = $0 }
        .onPreferenceChange(InnerWidthKey.self) { innerWidth = $0 }
    }
    
    private var messagesColumn: some View {
        VStack(spacing: 0) {
            ForEach(messages, id: \.id) { message in
                ChatMessageRowView(
                    message: message,
                    containerWidth: availableWidth,
                    isStreaming: isStreaming(message: message),
                    onRetry: { onRetry(message) }
                )
                .frame(minHeight: streamingMinHeight(for: message))
                .id(message.id)
            }
        }
    }

    private func streamingMinHeight(for message: MessageSnapshot) -> CGFloat? {
        guard isStreaming(message: message) else { return nil }
        return max(availableHeight - 100, 0)
    }

    private func handleStreamingStateChange(
        previousState: ConversationState,
        newState: ConversationState,
        proxy: ScrollViewProxy
    ) {
        guard let streamingMessageId else { return }
        if newState == .streaming, previousState != .streaming {
            proxy.scrollTo(streamingMessageId, anchor: .bottom)
        }
    }

    private func isStreaming(message: MessageSnapshot) -> Bool {
        guard conversationState == .streaming else { return false }
        if let streamingMessageId {
            return streamingMessageId == message.id
        }
        if let lastAssistant = messages.last(where: { $0.role == .assistant }) {
            return lastAssistant.id == message.id
        }
        return false
    }
}
