import SwiftUI

struct ChatConversationView: View {
    let messages: [MessageSnapshot]
    let assistantState: ChatConversationService.State
    let conversationState: ConversationState
    let assistantStatus: ChatListService.ConversationSummary.UIState
    let availableWidth: CGFloat
    let availableHeight: CGFloat
    let onRetry: () -> Void
    private static let bottomAnchor = "chat-conversation-bottom-anchor"
    @State private var proxy: ScrollViewProxy?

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
        #if os(iOS)
            .hideKeyboardOnTap()
//            .scrollDismissesKeyboard(.immediately)
        #endif
    }

    var conversations: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                VStack {
                    Spacer(minLength: 20)

                    messagesColumn
                        .frame(maxWidth: ChatStyles.conversationMaxWidth)
                        .padding(.trailing, ChatStyles.conversationPaddingHorizontal)
                    Color.clear
                        .id(Self.bottomAnchor)
                }
                .frame(maxWidth: .infinity)
                .onAppear {
                    Task {
                        proxy.scrollTo(Self.bottomAnchor, anchor: .bottom)
                    }
                }
                #if os(macOS)
                    .overlayScrollbars()
                #endif
            }
            .onAppear {
                self.proxy = proxy
            }
        }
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
            indicatorRow(text: "\(AppEnvironment.shared.appName) is thinking...", color: .secondary, showsSpinner: true)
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
            indicatorRow(text: message, color: .red, showsSpinner: false, retryAction: onRetry)
        }
    }

    @ViewBuilder
    private func indicatorRow(
        text: String,
        color: Color,
        showsSpinner: Bool,
        retryAction: (() -> Void)? = nil
    ) -> some View {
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

                if let retryAction {
                    Button(action: retryAction) {
                        Image(systemName: "arrow.clockwise.circle.fill")
                            .resizable()
                            .frame(width: 20, height: 20)
                            .foregroundStyle(color)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Retry inference")
                }
            }

            Spacer()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
