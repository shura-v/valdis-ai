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
    let assistantState: ChatConversationService.State
    let conversationState: ConversationState
    let assistantStatus: ChatListService.ConversationSummary.UIState
    let availableWidth: CGFloat
    let availableHeight: CGFloat
    private static let bottomAnchor = "chat-conversation-bottom-anchor"
    @State private var proxy: ScrollViewProxy?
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
                    .padding(.leading, 16)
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
            ScrollView(.vertical) {
                VStack {
                    Spacer(minLength: 20)

                    messagesColumn
                        .frame(maxWidth: 960)
                        .padding(.trailing, 16)
                        #if os(iOS)
                            .padding(.leading, padLeft)
                        #endif

                    Color.clear
                        .id(Self.bottomAnchor)
                }
                .frame(maxWidth: .infinity)
                .overlay(
                    GeometryReader { g in
                        Color.clear.preference(key: InnerWidthKey.self, value: g.size.width)
                    }
                )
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
            .onAppear {
                self.proxy = proxy
            }
        }
        .onPreferenceChange(OuterWidthKey.self) { outerWidth = $0 }
        .onPreferenceChange(InnerWidthKey.self) { innerWidth = $0 }
    }

    private var messagesColumn: some View {
        VStack(spacing: 0) {
            let visibleMessages = messages.filter(shouldDisplayMessage)
            ForEach(visibleMessages, id: \.id) { message in
                ChatMessageRowView(
                    message: message,
                    containerWidth: availableWidth,
                )
                .id(message.id)
            }

            statusIndicator
                .animation(.easeInOut(duration: 0.3), value: assistantStatus)
        }
    }

    private func shouldDisplayMessage(_ message: MessageSnapshot) -> Bool {
        return !message.text.isEmpty
    }

    @ViewBuilder
    private var statusIndicator: some View {
        switch assistantStatus {
        case .idle:
            EmptyView()
        case .sending:
            indicatorRow(text: "Sending...", color: .secondary, showsSpinner: true)
                .frame(minHeight: availableHeight - 100)
                .transition(
                    .asymmetric(
                        insertion: .opacity.combined(with: .move(edge: .bottom)),
                        removal: .opacity.combined(with: .scale(scale: 0.8))
                    )
                )
                .onAppear {
                    withAnimation(.easeInOut(duration: 0.3)) {
                        proxy?.scrollTo(Self.bottomAnchor, anchor: .bottom)
                    }
                }
        case .streaming:
            indicatorRow(text: "Valdis is thinking...", color: .secondary, showsSpinner: true)
                .frame(minHeight: availableHeight - 100)
                .transition(
                    .asymmetric(
                        insertion: .opacity.combined(with: .move(edge: .bottom)),
                        removal: .opacity.combined(with: .scale(scale: 0.8))
                    )
                )
                .onAppear {
                    withAnimation(.easeInOut(duration: 0.3)) {
                        proxy?.scrollTo(Self.bottomAnchor, anchor: .bottom)
                    }
                }
        case .error(let message):
            indicatorRow(text: message, color: .red, showsSpinner: false)
        }
    }

    @ViewBuilder
    private func indicatorRow(text: String, color: Color, showsSpinner: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                if showsSpinner {
                    ProgressView()
                        .progressViewStyle(.circular)
                        .controlSize(.small)
                }

                Text(text)
                    .font(.system(size: 15))
                    .foregroundStyle(color)
            }

            Spacer()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
