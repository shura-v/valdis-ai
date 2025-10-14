//
//  ChatListRow.swift
//  Valdis
//
//  Created by super on 12.10.2025.
//
import SwiftUI

struct ChatListRow: View {
    let conversation: ChatListService.ConversationSummary
    let isSelected: Bool
    let onSelect: () -> Void
    let onRename: () -> Void
    let onDelete: () -> Void

    var body: some View {
        Button(action: onSelect) {
            rowContent
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button(action: onRename) {
                Label("Rename", systemImage: "pencil")
            }

            Button(role: .destructive, action: onDelete) {
                Label("Delete", systemImage: "trash")
            }
        }
        .accessibilityAddTraits(.isButton)
    }

    private var title: String {
        conversation.listDisplayTitle
    }

    private var timestamp: String {
        conversation.lastActivityAt.formatted(date: .abbreviated, time: .shortened)
    }

    @ViewBuilder
    private var rowContent: some View {
        HStack {
            Text(title)
                .lineLimit(1)
            Spacer()
        }
        #if os(macOS)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(isSelected ? Color.gray.opacity(0.2) : Color.clear)
            .cornerRadius(8)
        #else
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(isSelected ? Color.accentColor.opacity(0.12) : Color.clear)
            )
        #endif
    }
}
