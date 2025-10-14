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
        content
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            #if os(macOS)
            .onTapGesture(perform: onSelect)
            .accessibilityAddTraits(.isButton)
            #endif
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

    @ViewBuilder
    private var content: some View {
        HStack {
            Text(conversation.listDisplayTitle)
                .lineLimit(1)
            Spacer()
        }
        #if os(macOS)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        #else
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        #endif
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(isSelected ? .gray.opacity(0.3) : .clear, in: .rect(cornerRadius: 8))
    }
}
