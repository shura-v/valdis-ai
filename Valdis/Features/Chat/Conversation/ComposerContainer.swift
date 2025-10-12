//
//  ComposerContainer.swift
//  Valdis
//
//  Created by super on 12.10.2025.
//

import SwiftUI

struct ComposerContainer: View {
    @EnvironmentObject private var chatConversationService: ChatConversationService
    @EnvironmentObject private var composerStore: ChatConversationService.ComposerStore
    @EnvironmentObject private var conversationStore: ChatConversationService.ConversationStore

    var body: some View {
        ChatComposerView(
            text: draftBinding,
            canSend: canSend,
            onSend: sendMessage
        )
        .padding(.horizontal, ChatStyles.composerContainerPaddingHorizontal)
        .padding(.bottom, ChatStyles.composerContainerPaddingBottom)
    }

    private var canSend: Bool {
        chatConversationService.isAwaitingConversationAck == false
    }

    private var draftBinding: Binding<String> {
        composerStore.binding(for: conversationStore.currentConversationId)
    }

    private func sendMessage() {
        let currentText = draftBinding.wrappedValue
        chatConversationService.sendText(currentText)
        composerStore.clearDraft(for: conversationStore.currentConversationId)
    }
}
