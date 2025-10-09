import SwiftData
import SwiftUI

struct ChatListView: View {
    @EnvironmentObject private var assistantService: AssistantService

    @Query(
        sort: [
            SortDescriptor(\Conversation.lastActivityAt, order: .reverse),
            SortDescriptor(\Conversation.createdAt, order: .reverse)
        ]
    )
    private var conversations: [Conversation]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header

            if conversations.isEmpty {
                emptyState
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        ForEach(conversations, id: \.id) { conversation in
                            ChatListRow(
                                conversation: conversation,
                                isSelected: assistantService.currentConversationId == conversation.id
                            ) {
                                assistantService.setConversationId(conversation.id)
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
        }
        .padding(.horizontal, 16)
    }

    private var header: some View {
        Text("Chats")
            .font(.headline)
            .foregroundStyle(.primary)
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("No chats yet")
                .font(.subheadline)
                .foregroundStyle(Color.secondary)

            Text("Start a conversation to see it here")
                .font(.footnote)
                .foregroundStyle(Color.secondary.opacity(0.8))
        }
        .padding(.vertical, 12)
    }
}

private struct ChatListRow: View {
    let conversation: Conversation
    let isSelected: Bool
    let onSelect: () -> Void

    var body: some View {
        Button(action: onSelect) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.subheadline)
                    .fontWeight(.semibold)
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                Text(timestamp)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 8)
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(background)
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private var title: String {
        if let title = conversation.title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
            return title
        }

        let formatted = ChatListRow.fallbackDateFormatter.string(from: conversation.lastActivityAt)
        return "new chat (\(formatted))"
    }

    private var timestamp: String {
        conversation.lastActivityAt.formatted(date: .abbreviated, time: .shortened)
    }

    @ViewBuilder
    private var background: some View {
        if isSelected {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.accentColor.opacity(0.12))
        } else {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.clear)
        }
    }

    private static let fallbackDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = .current
        formatter.dateFormat = "d MMMM HH:mm"
        return formatter
    }()
}
