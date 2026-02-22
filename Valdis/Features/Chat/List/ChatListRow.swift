//
//  ChatListRow.swift
//  Valdis
//
//  Created by super on 12.10.2025.
//
import SwiftUI

struct ChatListRow: View {
    let conversation: ConversationSnapshot
    let isEditingConversation: Bool
    let onRename: () -> Void
    let onDelete: () -> Void
    let onUpdateTitle: () -> Void
    let isTitleUpdateDisabled: Bool

    var body: some View {
        HStack {
            Text(conversation.listDisplayTitle)
                .lineLimit(1)
            Spacer()
            if isEditingConversation {
                Image(systemName: "pencil")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Editing message")
            }
        }
            #if os(iOS)
            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                Button(role: .destructive, action: onDelete) {
                    Label("Delete", systemImage: "trash")
                }
                Button(action: onRename) {
                    Label("Rename", systemImage: "pencil")
                }
            }
            #endif
            .contextMenu {
                Button(action: onRename) {
                    Label("Rename", systemImage: "pencil")
                }
                Button(action: onUpdateTitle) {
                    Label("Update title with AI", systemImage: "wand.and.stars")
                }
                .disabled(isTitleUpdateDisabled)
                Button(role: .destructive, action: onDelete) {
                    Label("Delete", systemImage: "trash")
                }
            }
    }
}
