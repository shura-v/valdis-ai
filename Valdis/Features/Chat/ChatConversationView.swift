import SwiftUI

struct ChatConversationView: View {
    let messages: [MessageSnapshot]
    let assistantState: AssistantService.State
    let availableWidth: CGFloat
    let availableHeight: CGFloat
    let onRetry: (MessageSnapshot) -> Void
    let bottomId: UUID = UUID()

    @State private var hasInitiallyScrolled = false
    @State private var contentHeight: CGFloat = 0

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
                VStack(alignment: .leading) {
                    VStack(alignment: .leading, spacing: -8) {
                        ForEach(messages) { message in
                            ChatMessageRowView(
                                message: message,
                                containerWidth: availableWidth,
                                onRetry: { onRetry(message) }
                            )
                            .id(message.id)
                        }
                    }
                    Spacer()
                        .id(bottomId)
                }
                .padding(.top, 16)
                .padding(.trailing, 12)
                .padding(.leading, 24)
                .background(
                    // Невидимый GeometryReader для отслеживания высоты контента
                    GeometryReader { geometry in
                        Color.clear
                            .preference(key: ContentHeightPreferenceKey.self, value: geometry.size.height)
                    }
                )
                .onPreferenceChange(ContentHeightPreferenceKey.self) { height in
                    contentHeight = height
                }
                .onChange(of: assistantState) { old, new in
                    guard old != .idle, new == .idle else { return }

                    scrollToBottomWithRetries(proxy: proxy)
                }
                .onChange(of: messages.count) { previousCount, newCount in
                    if newCount > previousCount, let lastMessage = messages.last {
                        withAnimation(.easeOut(duration: 0.3)) {
                            proxy.scrollTo(lastMessage.id, anchor: .top)
                        }
                    }
                }
                .onAppear {
                    proxy.scrollTo(bottomId, anchor: .bottom)
                }
            }
        }
    }

    // Функция для многократного скролла с интервалами
    private func scrollToBottomWithRetries(proxy: ScrollViewProxy, attempt: Int = 0) {
        let maxAttempts = 3
        let delays: [Double] = [0.1, 0.3, 0.6]

        guard attempt < maxAttempts else { return }

        DispatchQueue.main.asyncAfter(deadline: .now() + delays[attempt]) {
            withAnimation(.easeOut(duration: 0.3)) {
                proxy.scrollTo(bottomId, anchor: .bottom)
            }

            // Рекурсивно повторяем для надежности
            scrollToBottomWithRetries(proxy: proxy, attempt: attempt + 1)
        }
    }
}

// PreferenceKey для отслеживания высоты контента
private struct ContentHeightPreferenceKey: PreferenceKey {
    static var defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}
