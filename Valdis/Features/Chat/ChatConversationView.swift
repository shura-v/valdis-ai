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
    let inferenceState: ConversationState
    let streamingAssistantMessageId: UUID?
    let availableWidth: CGFloat
    let availableHeight: CGFloat
    let onRetry: (MessageSnapshot) -> Void
    private static let bottomAnchor = "chat-conversation-bottom-anchor"
    @State private var trackedStreamingAssistantMessageId: MessageSnapshot.ID?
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
                .onChange(of: streamingAssistantMessageId) { previous, newValue in
                    handleStreamingStateChange(previousId: previous, newId: newValue, proxy: proxy)
                }
                .onAppear {
                    trackedStreamingAssistantMessageId = streamingAssistantMessageId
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
        guard trackedStreamingAssistantMessageId == message.id else { return nil }
        return max(availableHeight - 100, 0)
    }

    private func handleStreamingStateChange(previousId: UUID?, newId: UUID?, proxy: ScrollViewProxy) {
        if previousId != newId, let newId {
            trackedStreamingAssistantMessageId = newId
            proxy.scrollTo(newId, anchor: .bottom)
        } else if newId == nil {
            trackedStreamingAssistantMessageId = nil
        }
    }

    private func isStreaming(message: MessageSnapshot) -> Bool {
        guard message.role == .assistant else { return false }
        guard inferenceState == .streaming else { return false }
        return trackedStreamingAssistantMessageId == message.id
    }
}
