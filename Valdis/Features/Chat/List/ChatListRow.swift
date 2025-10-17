//
//  ChatListRow.swift
//  Valdis
//
//  Created by super on 12.10.2025.
//
import SwiftUI

struct ChatListRow: View {
    let conversation: ChatListService.ConversationSummary
    let onRename: () -> Void
    let onDelete: () -> Void

    var body: some View {
        HStack {
            Text(conversation.listDisplayTitle)
                .lineLimit(1)
            Spacer()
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
                Button(role: .destructive, action: onDelete) {
                    Label("Delete", systemImage: "trash")
                }
            }
    }
}
